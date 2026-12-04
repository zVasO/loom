// @ts-check
// The sources the watch reads, as plain requests and normalizers: what to ask
// (URL, headers), and how each answer becomes the watch's items. No network
// here — app.js sends the requests through loom.http.fetch.

(() => {
  "use strict";

  const root = /** @type {any} */ (globalThis);
  /** @type {TechWatchTypes.Namespace} */
  const TechWatch = (root.TechWatch = root.TechWatch || /** @type {any} */ ({}));

  const SUMMARY_MAX = 400;

  /** "owner/repo", or null. @param {string} text */
  function parseRepo(text) {
    const match = /^\s*(?:https:\/\/github\.com\/)?([A-Za-z0-9-]{1,39})\/([A-Za-z0-9._-]{1,100}?)(?:\.git)?\/?\s*$/.exec(text);
    return match && match[2] !== "." && match[2] !== ".." ? match[1] + "/" + match[2] : null;
  }

  /** A subreddit name without "r/", or null. @param {string} text */
  function parseSubreddit(text) {
    const name = text.trim().replace(/^\/?r\//i, "");
    return /^[A-Za-z0-9_]{2,21}$/.test(name) ? name : null;
  }

  /** A Lobsters tag, or null. @param {string} text */
  function parseLobstersTag(text) {
    const tag = text.trim().toLowerCase();
    return /^[a-z0-9_-]{1,25}$/.test(tag) ? tag : null;
  }

  /** A dev.to tag, or null. @param {string} text */
  function parseDevtoTag(text) {
    const tag = text.trim().toLowerCase().replace(/^#/, "");
    return /^[a-z0-9]{1,30}$/.test(tag) ? tag : null;
  }

  /** A GitHub language as its search knows it (swift, typescript, c++), or null. @param {string} text */
  function parseLanguage(text) {
    const language = text.trim().toLowerCase();
    return /^[a-z0-9+#.-]{1,30}$/.test(language) ? language : null;
  }

  /**
   * What a release says about itself: "breaking" when its notes announce a
   * break, "majeure" when its version is x.0.0.
   * @param {string} tag @param {string} body
   * @returns {string[]}
   */
  function releaseMarks(tag, body) {
    /** @type {string[]} */ const marks = [];
    if (/breaking[\s_-]*changes?|\bBREAKING\b|⚠️|\bincompatib|\bmigration guide\b/i.test(body)) marks.push("breaking");
    const version = /(\d+)\.(\d+)(?:\.(\d+))?/.exec(tag);
    if (version && Number(version[1]) > 0 && version[2] === "0" && (version[3] === undefined || version[3] === "0")) marks.push("majeure");
    return marks;
  }

  /**
   * A feed address the watch can read: HTTPS, a host name, no credentials.
   * @param {string} text
   * @returns {{ url: string, host: string } | { error: string }}
   */
  function parseFeedUrl(text) {
    let url;
    try {
      url = new URL(text.trim());
    } catch {
      return { error: "Ce n'est pas une adresse web." };
    }
    if (url.protocol === "http:") return { error: "Loom ne lit que des flux en HTTPS — essayez https://" + url.host + url.pathname };
    if (url.protocol !== "https:") return { error: "Une adresse de flux commence par https://." };
    if (url.username || url.password) return { error: "Pas d'identifiants dans l'adresse." };
    if (url.port && url.port !== "443") return { error: "Pas de port dans l'adresse." };
    const host = url.hostname.toLowerCase();
    if (!/^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(host) || /^[0-9.]+$/.test(host)) {
      return { error: "L'adresse doit nommer un site (pas une adresse IP)." };
    }
    url.hash = "";
    return { url: url.href, host };
  }

  /**
   * Everything to fetch for one round.
   * @param {TechWatchTypes.Settings} settings @param {number} now @param {string | null} githubToken
   * @returns {TechWatchTypes.SourceRequest[]}
   */
  function requestsFor(settings, now, githubToken) {
    /** @type {TechWatchTypes.SourceRequest[]} */ const requests = [];
    if (settings.hn.enabled) {
      const since = Math.floor(now / 1000) - 48 * 3600;
      const filters = encodeURIComponent("created_at_i>" + since + ",points>=" + settings.hn.minPoints);
      const query = settings.hn.query ? "&query=" + encodeURIComponent(settings.hn.query) : "";
      requests.push({
        key: "hn", kind: "hn", label: "Hacker News",
        url: "https://hn.algolia.com/api/v1/search_by_date?tags=story&hitsPerPage=50&numericFilters=" + filters + query,
        headers: {},
      });
    }
    for (const repo of settings.github.repos) {
      /** @type {Record<string, string>} */
      const headers = { Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28" };
      if (githubToken) headers.Authorization = "Bearer " + githubToken;
      requests.push({
        key: "github:" + repo, kind: "github", label: repo, repo,
        url: "https://api.github.com/repos/" + repo + "/releases?per_page=5", headers,
      });
    }
    for (const subreddit of settings.reddit.subreddits) {
      requests.push({
        key: "reddit:" + subreddit, kind: "reddit", label: "r/" + subreddit, subreddit,
        url: "https://www.reddit.com/r/" + subreddit + "/top.json?t=day&limit=25",
        headers: { "User-Agent": "loom-tech-watch/1.0" },
      });
    }
    for (const tag of settings.devto.tags) {
      requests.push({
        key: "devto:" + tag, kind: "devto", label: "dev.to #" + tag,
        url: "https://dev.to/api/articles?tag=" + encodeURIComponent(tag) + "&top=2&per_page=20",
        headers: {},
      });
    }
    if (settings.trending.enabled) {
      // Repositories born this week that already gather stars: what is rising.
      const since = new Date(now - 7 * 24 * 3600_000).toISOString().slice(0, 10);
      const languages = settings.trending.languages.length ? settings.trending.languages : [""];
      /** @type {Record<string, string>} */
      const headers = { Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28" };
      if (githubToken) headers.Authorization = "Bearer " + githubToken;
      for (const language of languages) {
        const query = "created:>" + since + " stars:>=" + settings.trending.minStars + (language ? " language:" + language : "");
        requests.push({
          key: "trending" + (language ? ":" + language : ""), kind: "trending",
          label: "GitHub montants" + (language ? " · " + language : ""),
          url: "https://api.github.com/search/repositories?q=" + encodeURIComponent(query) + "&sort=stars&order=desc&per_page=15",
          headers,
        });
      }
    }
    if (settings.lobsters.enabled) {
      const tags = settings.lobsters.tags;
      requests.push({
        key: "lobsters", kind: "lobsters", label: "Lobsters",
        url: tags.length ? "https://lobste.rs/t/" + tags.join(",") + ".json" : "https://lobste.rs/hottest.json",
        headers: {},
      });
    }
    for (const feed of settings.feeds) {
      requests.push({ key: "rss:" + feed.url, kind: "rss", label: feed.title || feed.host, url: feed.url, headers: {} });
    }
    return requests;
  }

  /**
   * An item, checked: a title and an http(s) link, or nothing.
   * @param {Partial<TechWatchTypes.Item> & { url?: unknown, title?: unknown }} raw
   * @returns {TechWatchTypes.Item | null}
   */
  function item(raw) {
    const { clip, safeUrl } = TechWatch.text;
    const url = safeUrl(raw.url);
    const title = clip(raw.title, 200);
    if (!url || !title || !raw.id || !raw.source) return null;
    /** @type {TechWatchTypes.Item} */ const out = {
      id: raw.id, source: raw.source, sourceLabel: clip(raw.sourceLabel, 60), title, url,
      publishedAt: Number.isFinite(raw.publishedAt) ? /** @type {number} */ (raw.publishedAt) : 0,
      summary: clip(raw.summary, SUMMARY_MAX),
    };
    const discussion = safeUrl(raw.discussionUrl);
    if (discussion && discussion !== url) out.discussionUrl = discussion;
    if (raw.author) out.author = clip(raw.author, 60);
    if (Number.isFinite(raw.score)) out.score = /** @type {number} */ (raw.score);
    if (raw.tags && raw.tags.length) out.tags = raw.tags.slice(0, 6).map((tag) => clip(tag, 30));
    return out;
  }

  /** @param {(TechWatchTypes.Item | null)[]} items */
  const present = (items) => /** @type {TechWatchTypes.Item[]} */ (items.filter(Boolean));

  /** Algolia's HN search. @param {any} json */
  function normalizeHN(json) {
    const hits = Array.isArray(json?.hits) ? json.hits : [];
    return present(hits.map((/** @type {any} */ hit) => {
      const discussionUrl = "https://news.ycombinator.com/item?id=" + encodeURIComponent(String(hit.objectID));
      return item({
        id: "hn:" + hit.objectID, source: "hn", sourceLabel: "Hacker News",
        title: hit.title, url: hit.url || discussionUrl, discussionUrl,
        author: hit.author, publishedAt: Number(hit.created_at_i) * 1000, score: Number(hit.points),
        summary: hit.story_text ? TechWatch.text.markdownToText(hit.story_text) : "",
      });
    }));
  }

  /** GitHub's releases of one repository. @param {any} json @param {string} repo */
  function normalizeGitHubReleases(json, repo) {
    const releases = Array.isArray(json) ? json : [];
    return present(releases.filter((release) => release && !release.draft).map((release) => {
      const tag = String(release.tag_name || "");
      const name = String(release.name || "").trim();
      const marks = releaseMarks(tag, String(release.body || ""));
      if (release.prerelease) marks.push("pre-release");
      return item({
        id: "gh:" + repo + ":" + (release.id ?? tag), source: "github", sourceLabel: repo,
        title: repo + " " + tag + (name && name !== tag ? " — " + name : ""),
        url: release.html_url, author: release.author?.login,
        publishedAt: Date.parse(release.published_at || release.created_at),
        summary: TechWatch.text.markdownToText(release.body),
        tags: marks.length ? marks : undefined,
      });
    }));
  }

  /** A subreddit's top of the day. @param {any} json @param {string} subreddit */
  function normalizeReddit(json, subreddit) {
    const children = Array.isArray(json?.data?.children) ? json.data.children : [];
    return present(children.map((/** @type {any} */ child) => child?.data)
      .filter((/** @type {any} */ post) => post && !post.stickied && !post.over_18)
      .map((/** @type {any} */ post) => {
        const discussionUrl = "https://www.reddit.com" + String(post.permalink || "");
        return item({
          id: "reddit:" + post.id, source: "reddit", sourceLabel: "r/" + subreddit,
          title: post.title, url: post.url_overridden_by_dest || discussionUrl, discussionUrl,
          author: post.author, publishedAt: Number(post.created_utc) * 1000, score: Number(post.score),
          summary: post.selftext ? TechWatch.text.markdownToText(post.selftext) : "",
        });
      }));
  }

  /** Lobsters' hottest, or a tag page. @param {any} json */
  function normalizeLobsters(json) {
    const stories = Array.isArray(json) ? json : [];
    return present(stories.map((story) => item({
      id: "lobsters:" + story.short_id, source: "lobsters", sourceLabel: "Lobsters",
      title: story.title, url: story.url || story.comments_url, discussionUrl: story.comments_url,
      author: typeof story.submitter_user === "string" ? story.submitter_user : story.submitter_user?.username,
      publishedAt: Date.parse(story.created_at), score: Number(story.score),
      summary: story.description_plain || "", tags: Array.isArray(story.tags) ? story.tags : undefined,
    })));
  }

  /** dev.to's top articles of a tag. @param {any} json @param {string} tag */
  function normalizeDevto(json, tag) {
    const articles = Array.isArray(json) ? json : [];
    return present(articles.map((article) => item({
      id: "devto:" + article.id, source: "devto", sourceLabel: "dev.to #" + tag,
      title: article.title, url: article.url || article.canonical_url,
      author: article.user?.username, publishedAt: Date.parse(article.published_at || article.created_at),
      score: Number(article.positive_reactions_count ?? article.public_reactions_count),
      summary: article.description || "",
      tags: Array.isArray(article.tag_list) ? article.tag_list : undefined,
    })));
  }

  /** GitHub's search: repositories created this week, most starred first. @param {any} json @param {string} label */
  function normalizeTrending(json, label) {
    const repos = Array.isArray(json?.items) ? json.items : [];
    return present(repos.filter((/** @type {any} */ repo) => repo && !repo.fork && !repo.archived).map((/** @type {any} */ repo) => item({
      id: "trend:" + repo.id, source: "trending", sourceLabel: label,
      title: String(repo.full_name || "") + (repo.description ? " — " + repo.description : ""),
      url: repo.html_url, author: repo.owner?.login,
      publishedAt: Date.parse(repo.created_at), score: Number(repo.stargazers_count),
      summary: repo.description || "",
      tags: [repo.language, ...(Array.isArray(repo.topics) ? repo.topics.slice(0, 4) : [])].filter(Boolean),
    })));
  }

  TechWatch.sources = Object.freeze({
    parseRepo, parseSubreddit, parseLobstersTag, parseDevtoTag, parseLanguage, parseFeedUrl, requestsFor, item,
    releaseMarks, normalizeHN, normalizeGitHubReleases, normalizeReddit, normalizeLobsters, normalizeDevto,
    normalizeTrending,
  });
})();
