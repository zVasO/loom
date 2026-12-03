// @ts-check
// What the watch keeps, and in which order: merging a round into the stored
// items (the same article on HN, Lobsters and Reddit is one item), ranking,
// muting, and staying within loom.storage's megabyte.

(() => {
  "use strict";

  const root = /** @type {any} */ (globalThis);
  /** @type {TechWatchTypes.Namespace} */
  const TechWatch = (root.TechWatch = root.TechWatch || /** @type {any} */ ({}));

  const DAY = 24 * 3600 * 1000;
  /** Items the reader kept: never pruned, up to this many. */
  const MAX_SAVED = 100;
  const TRACKING = /^(utm_[a-z]+|ref|ref_src|fbclid|gclid|mc_cid|mc_eid)$/i;

  /** A URL as two sources would agree on it: no tracking, no fragment, no www. @param {string} value */
  function canonicalUrl(value) {
    try {
      const url = new URL(value);
      const host = url.hostname.toLowerCase().replace(/^www\./, "");
      const kept = [...url.searchParams.entries()].filter(([name]) => !TRACKING.test(name));
      const search = kept.length ? "?" + new URLSearchParams(kept).toString() : "";
      const path = url.pathname.length > 1 ? url.pathname.replace(/\/+$/, "") : "";
      return host + path + search;
    } catch {
      return value;
    }
  }

  /**
   * A round's items into the stored ones: known ids are refreshed (score,
   * title), an article already known from another source gains an `alsoOn`,
   * the rest is new.
   * @param {TechWatchTypes.StoredItem[]} stored @param {TechWatchTypes.Item[]} fresh @param {number} now
   * @returns {{ items: TechWatchTypes.StoredItem[], added: number }}
   */
  function mergeItems(stored, fresh, now) {
    const items = stored.map((item) => ({ ...item }));
    const byId = new Map(items.map((item) => [item.id, item]));
    const byUrl = new Map(items.map((item) => [canonicalUrl(item.url), item]));
    let added = 0;
    for (const item of fresh) {
      const known = byId.get(item.id);
      if (known) {
        known.title = item.title;
        if (item.score !== undefined) known.score = item.score;
        continue;
      }
      const key = canonicalUrl(item.url);
      const twin = byUrl.get(key);
      if (twin && twin.source !== item.source) {
        const also = twin.alsoOn || (twin.alsoOn = []);
        if (!also.some((other) => other.id === item.id)) {
          also.push({ id: item.id, source: item.source, sourceLabel: item.sourceLabel,
                      discussionUrl: item.discussionUrl, score: item.score });
        }
        continue;
      }
      if (twin) continue;
      const kept = { ...item, firstSeenAt: now };
      items.push(kept);
      byId.set(kept.id, kept);
      byUrl.set(key, kept);
      added += 1;
    }
    return { items, added };
  }

  /** The keywords an item mentions. @param {TechWatchTypes.Item} item @param {string[]} keywords */
  function matchKeywords(item, keywords) {
    const haystack = (item.title + " " + item.summary + " " + (item.tags || []).join(" ")).toLowerCase();
    return keywords.filter((keyword) => haystack.includes(keyword.toLowerCase()));
  }

  /** @param {TechWatchTypes.Item} item @param {string[]} muted */
  function isMuted(item, muted) {
    return matchKeywords(item, muted).length > 0;
  }

  /** Scores on one scale: an HN hundred, a Reddit five hundred, a Lobsters twenty. @param {TechWatchTypes.Item} item */
  function weight(item) {
    switch (item.source) {
      case "hn": return (item.score ?? 0) / 100;
      case "reddit": return (item.score ?? 0) / 500;
      case "lobsters": return (item.score ?? 0) / 20;
      case "devto": return (item.score ?? 0) / 50;
      case "trending": return (item.score ?? 0) / 150;
      case "github": return item.tags?.includes("breaking") ? 3 : 2;
      default: return 1.2;
    }
  }

  /**
   * Best first: popularity (log), freshness, the reader's keywords, being on
   * several sites at once.
   * @param {TechWatchTypes.StoredItem[]} items @param {TechWatchTypes.Settings} settings @param {number} now
   */
  function rank(items, settings, now) {
    const score = (/** @type {TechWatchTypes.StoredItem} */ item) => {
      const when = item.publishedAt || item.firstSeenAt;
      const ageHours = Math.max(0, now - when) / 3600_000;
      return Math.log2(1 + weight(item)) + Math.exp(-ageHours / 36)
        + 2 * matchKeywords(item, settings.keywords).length + 0.5 * (item.alsoOn?.length ?? 0);
    };
    return items.map((item) => ({ item, score: score(item) }))
      .sort((a, b) => b.score - a.score || b.item.firstSeenAt - a.item.firstSeenAt)
      .map((entry) => entry.item);
  }

  /**
   * What a digest is about: items first seen since `since`, not muted, the
   * best `maxItems`.
   * @param {TechWatchTypes.StoredItem[]} items @param {TechWatchTypes.Settings} settings @param {number} since @param {number} now
   */
  function selectForDigest(items, settings, since, now) {
    const fresh = items.filter((item) => item.firstSeenAt >= since && !isMuted(item, settings.muted));
    return rank(fresh, settings, now).slice(0, settings.maxItems);
  }

  /**
   * Old items out: past `maxAgeDays`, and past `maxPerSource` per source or
   * `maxItems` in all — the newest stay.
   * @param {TechWatchTypes.StoredItem[]} items @param {number} now
   * @param {{ maxPerSource?: number, maxItems?: number, maxAgeDays?: number }} [limits]
   */
  function prune(items, now, limits = {}) {
    const { maxPerSource = 60, maxItems = 400, maxAgeDays = 14 } = limits;
    // What the reader kept stays, whatever its age — up to MAX_SAVED.
    const saved = items.filter((item) => item.saved === true)
      .sort((a, b) => b.firstSeenAt - a.firstSeenAt).slice(0, MAX_SAVED);
    const newest = items.filter((item) => item.saved !== true && now - item.firstSeenAt <= maxAgeDays * DAY)
      .sort((a, b) => b.firstSeenAt - a.firstSeenAt || b.publishedAt - a.publishedAt);
    /** @type {Map<string, number>} */ const perSource = new Map();
    /** @type {TechWatchTypes.StoredItem[]} */ const kept = [...saved];
    for (const item of newest) {
      const key = item.source === "lobsters" || item.source === "hn" ? item.source : item.source + ":" + item.sourceLabel;
      const count = perSource.get(key) ?? 0;
      if (count >= maxPerSource) continue;
      perSource.set(key, count + 1);
      kept.push(item);
      if (kept.length >= maxItems) break;
    }
    return kept;
  }

  /** Bytes of a value as storage holds it. @param {unknown} value */
  function byteSize(value) {
    return new TextEncoder().encode(JSON.stringify(value ?? null)).length;
  }

  /**
   * Items and digests cut until they fit `budget` bytes: older digests first
   * (the latest stays), then the oldest items.
   * @param {TechWatchTypes.StoredItem[]} items @param {TechWatchTypes.Digest[]} digests @param {number} budget
   */
  function fitBudget(items, digests, budget) {
    // Kept items first: a cut takes the oldest of the others before them.
    let keptItems = [...items].sort((a, b) => Number(b.saved === true) - Number(a.saved === true)
      || b.firstSeenAt - a.firstSeenAt);
    let keptDigests = [...digests];
    while (byteSize(keptItems) + byteSize(keptDigests) > budget) {
      if (keptDigests.length > 1) {
        keptDigests = keptDigests.slice(0, -1);
      } else if (keptItems.length > 0) {
        keptItems = keptItems.slice(0, Math.floor(keptItems.length * 0.9));
      } else {
        break;
      }
    }
    return { items: keptItems, digests: keptDigests };
  }

  /** Lowercase, without accents: "Évolution" finds "evolution". @param {string} text */
  function fold(text) {
    return text.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  }

  /**
   * The items a reader (or an agent) looks for: every word of `query` in the
   * title, the excerpt, the source or the tags — best first.
   * @param {TechWatchTypes.StoredItem[]} items @param {TechWatchTypes.Settings} settings @param {number} now
   * @param {TechWatchTypes.SearchOptions} [options]
   */
  function search(items, settings, now, options = {}) {
    const words = fold(options.query || "").split(/\s+/).filter(Boolean);
    const since = options.days && options.days > 0 ? now - options.days * DAY : -Infinity;
    const source = options.source ? fold(options.source) : "";
    const found = items.filter((item) => {
      if (options.savedOnly && item.saved !== true) return false;
      if (options.unreadOnly && item.read === true) return false;
      if (!options.includeMuted && isMuted(item, settings.muted)) return false;
      if ((item.publishedAt || item.firstSeenAt) < since && item.firstSeenAt < since) return false;
      if (source && !fold(item.source + " " + item.sourceLabel).includes(source)) return false;
      if (!words.length) return true;
      const haystack = fold([item.title, item.summary, item.sourceLabel, ...(item.tags || [])].join(" "));
      return words.every((word) => haystack.includes(word));
    });
    return rank(found, settings, now).slice(0, Math.max(1, Math.min(options.limit ?? 150, 400)));
  }

  const STOPWORDS = new Set((
    "the a an and or of to in on for with without from by at as is are was be been it its this that these those "
    + "how why what when who your you we our my i vs via into about over new now just more than not no can will "
    + "show ask hn tell using use used make made get got one two all out up de la le les des du un une et ou en "
    + "pour par sur dans avec sans est sont au aux ce cet cette ces son sa ses qui que quoi comment pourquoi plus "
    + "release released version v2 v3 2025 2026 2027"
  ).split(" "));

  /**
   * What comes back in the items of the last `days`: the reader's keywords
   * (how many items name each), and the title words that recur.
   * @param {TechWatchTypes.StoredItem[]} items @param {string[]} keywords @param {number} now @param {number} [days]
   * @returns {TechWatchTypes.Trends}
   */
  function trends(items, keywords, now, days = 7) {
    const recent = items.filter((item) => item.firstSeenAt >= now - days * DAY);
    const keywordCounts = keywords.map((term) => ({ term, count: recent.filter((item) => matchKeywords(item, [term]).length).length }))
      .filter((entry) => entry.count > 0).sort((a, b) => b.count - a.count);
    /** @type {Map<string, Set<string>>} */ const seen = new Map();
    const known = new Set(keywords.map(fold));
    for (const item of recent) {
      const words = new Set(fold(item.title).split(/[^a-z0-9+#.]+/)
        .map((word) => word.replace(/^[.]+|[.]+$/g, ""))
        .filter((word) => word.length >= 3 && !STOPWORDS.has(word) && !known.has(word) && !/^\d+$/.test(word)));
      for (const word of words) {
        if (!seen.has(word)) seen.set(word, new Set());
        /** @type {Set<string>} */ (seen.get(word)).add(item.id);
      }
    }
    const terms = [...seen.entries()].map(([term, ids]) => ({ term, count: ids.size }))
      .filter((entry) => entry.count >= 3).sort((a, b) => b.count - a.count || a.term.localeCompare(b.term)).slice(0, 10);
    return { days, total: recent.length, keywords: keywordCounts, terms };
  }

  TechWatch.curate = Object.freeze({
    canonicalUrl, mergeItems, matchKeywords, isMuted, rank, selectForDigest, prune, byteSize, fitBudget,
    search, trends, MAX_SAVED,
  });
})();
