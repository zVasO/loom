// @ts-check
/// <reference path="./tech-watch.d.ts" />
// The tech watch's three views — digest, items, settings — drawn from the
// page's state. Everything from a feed or from Claude is set with textContent;
// an href is only ever an http(s) URL the watch checked itself.

(() => {
  "use strict";

  const root = /** @type {any} */ (globalThis);
  /** @type {TechWatchTypes.Namespace} */
  const TechWatch = (root.TechWatch = root.TechWatch || /** @type {any} */ ({}));

  /**
   * @typedef {{
   *   class?: string, href?: string | null, type?: string, value?: string, placeholder?: string,
   *   title?: string, name?: string, min?: string, max?: string, hidden?: boolean, disabled?: boolean,
   *   checked?: boolean, selected?: boolean, dataset?: Record<string, string>, open?: boolean,
   *   rows?: string, spellcheck?: string,
   *   on?: Record<string, (event: Event) => void>,
   * }} Props
   * @typedef {Node | string | null | undefined | false} Child
   */

  /** @param {string} tag @param {Props} [props] @param {...(Child | Child[])} children @returns {HTMLElement} */
  function h(tag, props = {}, ...children) {
    const element = document.createElement(tag);
    for (const [key, value] of Object.entries(props)) {
      if (value === undefined || value === null || value === false) continue;
      if (key === "class") element.className = String(value);
      else if (key === "on") {
        for (const [name, handler] of Object.entries(/** @type {Record<string, any>} */ (value))) {
          element.addEventListener(name, handler);
        }
      } else if (key === "dataset") Object.assign(element.dataset, value);
      else if (key === "href") {
        const safe = TechWatch.text.safeUrl(value);
        if (safe) {
          element.setAttribute("href", safe);
          element.setAttribute("target", "_blank");
          element.setAttribute("rel", "noopener noreferrer");
        }
      } else if (key === "value" || key === "checked" || key === "selected" || key === "disabled" || key === "hidden") {
        /** @type {any} */ (element)[key] = value;
      } else element.setAttribute(key, String(value));
    }
    for (const child of children.flat()) {
      if (child === null || child === undefined || child === false) continue;
      element.append(typeof child === "string" ? document.createTextNode(child) : child);
    }
    return element;
  }

  const timeFormat = new Intl.DateTimeFormat("fr-FR", { hour: "2-digit", minute: "2-digit" });
  const dayFormat = new Intl.DateTimeFormat("fr-FR", { weekday: "long", day: "numeric", month: "long" });

  /** "il y a 3 h". @param {number} then @param {number} now */
  function ago(then, now) {
    const minutes = Math.max(0, Math.round((now - then) / 60_000));
    if (minutes < 1) return "à l'instant";
    if (minutes < 60) return "il y a " + minutes + " min";
    const hours = Math.round(minutes / 60);
    if (hours < 48) return "il y a " + hours + " h";
    return "il y a " + Math.round(hours / 24) + " j";
  }

  /** @param {number} time */
  function when(time) {
    return dayFormat.format(time) + " à " + timeFormat.format(time);
  }

  /** Fills `container` with what is there — a `cond && h(…)` that was false is skipped. @param {HTMLElement} container @param {...(Child | Child[])} children */
  function fill(container, ...children) {
    /** @type {(Node | string)[]} */ const nodes = [];
    for (const child of children.flat()) {
      if (child === null || child === undefined || child === false || child === "") continue;
      nodes.push(child);
    }
    container.replaceChildren(...nodes);
  }

  // MARK: - One item

  /**
   * @param {TechWatchTypes.DigestItem & Partial<TechWatchTypes.StoredItem>} item
   * @param {TechWatchTypes.ViewContext} context
   * @param {{ mustRead?: boolean }} [marks]
   */
  function itemRow(item, context, marks = {}) {
    const stored = context.items.find((candidate) => candidate.id === item.id);
    /** @type {TechWatchTypes.Item & Partial<TechWatchTypes.StoredItem>} */
    const full = { publishedAt: 0, summary: "", ...item, ...(stored || {}) };
    const read = stored ? stored.read === true : false;
    const keywords = stored ? TechWatch.curate.matchKeywords(stored, context.settings.keywords) : [];
    const isNew = stored && context.state.lastDigestAt !== null && stored.firstSeenAt > context.state.lastDigestAt;
    return h("li", { class: read ? "read" : "", dataset: { id: item.id } },
      h("a", { class: "title", href: full.url, on: { click: () => context.actions.markRead(item.id) } }, full.title),
      h("div", { class: "line" },
        h("span", { class: "chip" }, full.sourceLabel),
        marks.mustRead && h("span", { class: "chip must" }, "à lire"),
        isNew && h("span", { class: "chip must" }, "nouveau"),
        ...keywords.map((keyword) => h("span", { class: "chip kw" }, keyword)),
        full.tags?.includes("breaking") && h("span", { class: "chip breaking", title: "Ses notes annoncent un changement incompatible" }, "breaking"),
        full.tags?.includes("majeure") && h("span", { class: "chip must" }, "version majeure"),
        full.score !== undefined && h("span", {}, full.score + " pts"),
        stored && h("span", {}, ago(stored.publishedAt || stored.firstSeenAt, context.now)),
        full.discussionUrl && h("a", { href: full.discussionUrl }, "discussion"),
        ...(stored?.alsoOn || []).map((other) => other.discussionUrl
          ? h("a", { href: other.discussionUrl }, "aussi sur " + other.sourceLabel)
          : h("span", {}, "aussi sur " + other.sourceLabel)),
        !read && stored && h("button", { type: "button", class: "link", on: { click: () => context.actions.markRead(item.id) } }, "lu"),
        stored && h("button", {
          type: "button", class: "link" + (stored.saved ? " saved" : ""), dataset: { action: "save" },
          title: stored.saved ? "Retirer des favoris" : "Garder cet article : il ne sera jamais effacé",
          on: { click: () => context.actions.toggleSaved(item.id) },
        }, stored.saved ? "★ gardé" : "☆ garder"),
        h("button", {
          type: "button", class: "link", title: "Ouvre la feuille de lancement de Loom, avec l'article en contexte",
          dataset: { action: "session" }, on: { click: () => context.actions.sendToSession(full) },
        }, "→ session Claude")),
      stored?.summary && context.showSummaries && h("p", { class: "hint" }, stored.summary));
  }

  // MARK: - Digest

  /** @param {TechWatchTypes.Digest} digest @param {TechWatchTypes.ViewContext} context */
  function digestBody(digest, context) {
    const byId = new Map(digest.items.map((item) => [item.id, item]));
    const covered = new Set(digest.sections.flatMap((section) => section.itemIds));
    const must = new Set(digest.mustRead);
    const rows = (/** @type {string[]} */ ids) =>
      h("ul", { class: "items" }, ids.map((id) => byId.get(id)).filter(Boolean)
        .map((item) => itemRow(/** @type {TechWatchTypes.DigestItem} */ (item), context, { mustRead: must.has(/** @type {any} */ (item).id) })));
    const meta = [(digest.kind === "weekly" ? "Semaine — " : "") + when(digest.createdAt), digest.items.length + " articles"];
    if (digest.model) meta.push(digest.model);
    if (typeof digest.costUsd === "number") meta.push(digest.costUsd.toFixed(3) + " $");
    const others = digest.items.filter((item) => !covered.has(item.id)).map((item) => item.id);
    const copied = h("span", { class: "muted" });
    const actions = (digest.actions || []).filter((action) => byId.has(action.itemId));
    return [
      h("div", { class: "row" },
        digest.kind === "weekly" && h("span", { class: "chip must" }, "Synthèse de la semaine"),
        h("span", { class: "muted grow" }, meta.join(" · ")),
        h("button", {
          type: "button", class: "link", dataset: { action: "copy" }, title: "Le digest en Markdown, liens compris",
          on: { click: () => {
            void context.actions.copyMarkdown(digest).then((done) => { copied.textContent = done ? "copié" : "copie impossible"; });
          } },
        }, "Copier en Markdown"),
        copied),
      digest.error && h("p", { class: "warn" }, "Pas de résumé cette fois : " + digest.error),
      digest.headline && h("p", { class: "headline" }, digest.headline),
      digest.fallbackText && h("div", { class: "card" }, h("p", { class: "fallback" }, digest.fallbackText)),
      ...digest.sections.map((section) => h("div", { class: "card" },
        h("h3", {}, section.theme),
        section.summary && h("p", { class: "summary" }, section.summary),
        rows(section.itemIds))),
      actions.length > 0 && h("div", { class: "card try" },
        h("h3", {}, "À essayer"),
        h("ul", { class: "list" }, actions.map((action) => {
          const item = /** @type {TechWatchTypes.DigestItem} */ (byId.get(action.itemId));
          return h("li", {}, h("span", { class: "grow wrap" }, action.suggestion, " — ", h("a", { href: item.url }, item.title)));
        }))),
      digest.watchNext && digest.watchNext.length > 0 && h("div", { class: "card" },
        h("h3", {}, "À surveiller"),
        h("ul", { class: "list" }, digest.watchNext.map((line) => h("li", {}, h("span", { class: "grow wrap" }, line))))),
      others.length > 0 && h("div", { class: "card" },
        h("h3", {}, digest.sections.length ? "Aussi" : "Les articles"),
        rows(others)),
    ];
  }

  /** @param {HTMLElement} container @param {TechWatchTypes.ViewContext} context */
  function renderDigest(container, context) {
    const [latest, ...older] = context.digests;
    if (!latest) {
      const next = TechWatch.schedule.nextSlotAfter(context.now, context.settings.digestHour, context.settings.digestMinute);
      fill(container, h("p", { class: "empty" },
        context.busy.digest ? "Claude prépare le premier digest…"
          : "Pas encore de digest. Le premier arrive " + when(next) + " — ou tout de suite avec « Résumer maintenant »."));
      return;
    }
    const unread = context.unreadIds;
    fill(container,
      ...digestBody(latest, context),
      h("div", { class: "row" },
        unread.length > 0 && h("button", { type: "button", class: "ghost", on: { click: () => context.actions.markAllRead(unread) } },
          "Tout marquer comme lu"),
        h("button", {
          type: "button", class: "ghost", dataset: { action: "weekly" }, disabled: context.busy.weekly || context.busy.digest,
          title: "Claude relit les digests des sept derniers jours et en tire les tendances",
          on: { click: () => context.actions.runWeekly() },
        }, context.busy.weekly ? "Synthèse en cours…" : "Synthèse de la semaine")),
      older.length > 0 && h("h2", { class: "muted" }, "Digests précédents"),
      ...older.map((digest) => h("details", { class: "card" },
        h("summary", {}, (digest.kind === "weekly" ? "Semaine — " : "") + when(digest.createdAt)
          + (digest.headline ? " — " + digest.headline : "")),
        ...digestBody(digest, context))));
  }

  // MARK: - Items

  /** The Flux view's filters: kept across redraws, like the reader left them. */
  const filters = { query: "", source: "", days: 0, unreadOnly: false, savedOnly: false };

  /** The filters' bar, built once: a redraw under the reader's typing must not take the caret. @param {TechWatchTypes.ViewContext} context */
  function filterBar(context) {
    const query = /** @type {HTMLInputElement} */ (h("input", {
      type: "search", name: "query", class: "wide", placeholder: "Chercher : mcp, swift 6, worktree…", value: filters.query,
    }));
    let timer = 0;
    query.addEventListener("input", () => {
      clearTimeout(timer);
      timer = /** @type {any} */ (setTimeout(() => { filters.query = query.value; context.actions.rerender(); }, 150));
    });
    const source = /** @type {HTMLSelectElement} */ (h("select", { name: "source" }));
    const days = /** @type {HTMLSelectElement} */ (h("select", { name: "days" },
      [["0", "Tout"], ["1", "24 h"], ["3", "3 jours"], ["7", "7 jours"]].map(([value, label]) =>
        h("option", { value, selected: String(filters.days) === value }, label))));
    const toggle = (/** @type {"unreadOnly" | "savedOnly"} */ key, /** @type {string} */ label) => h("label", {},
      h("input", { type: "checkbox", name: key, checked: filters[key], on: { change: (event) => {
        filters[key] = /** @type {HTMLInputElement} */ (event.target).checked;
        context.actions.rerender();
      } } }), label);
    source.addEventListener("change", () => { filters.source = source.value; context.actions.rerender(); });
    days.addEventListener("change", () => { filters.days = Number(days.value); context.actions.rerender(); });
    return h("div", { class: "toolbar" },
      h("div", { class: "row" }, query, source, days, toggle("unreadOnly", "non lus"), toggle("savedOnly", "★ gardés")),
      h("p", { class: "trends muted" }),
      h("div", { class: "sources" }),
      h("div", { class: "results" }));
  }

  /**
   * The Flux view: filters, what comes back this week, the sources' health,
   * then the items. The bar stays; only what it shows is redrawn.
   * @param {HTMLElement} container @param {TechWatchTypes.ViewContext} context @param {{ force?: boolean }} [options]
   */
  function renderItems(container, context, options = {}) {
    if (options.force || !container.querySelector(".toolbar")) fill(container, filterBar(context));
    const bar = /** @type {HTMLElement} */ (container.querySelector(".toolbar"));
    const select = /** @type {HTMLSelectElement} */ (bar.querySelector("select[name='source']"));
    const labels = [...new Set(context.items.map((item) => item.sourceLabel))].sort((a, b) => a.localeCompare(b));
    if (filters.source && !labels.includes(filters.source)) labels.unshift(filters.source);
    select.replaceChildren(h("option", { value: "" }, "Toutes les sources"),
      ...labels.map((label) => h("option", { value: label, selected: label === filters.source }, label)));

    const trends = TechWatch.curate.trends(context.items, context.settings.keywords, context.now, 7);
    const trendText = (/** @type {TechWatchTypes.TrendEntry[]} */ list) => list.slice(0, 6).map((entry) => entry.term + " ×" + entry.count).join(", ");
    const trendParts = [];
    if (trends.keywords.length) trendParts.push("Vos sujets : " + trendText(trends.keywords));
    if (trends.terms.length) trendParts.push("Ce qui revient : " + trendText(trends.terms));
    /** @type {HTMLElement} */ (bar.querySelector(".trends")).textContent =
      trendParts.length ? "Cette semaine — " + trendParts.join(" · ") : "";

    const statuses = Object.entries(context.state.sources).map(([key, status]) => {
      const label = context.sourceLabels[key] || key;
      return status.error
        ? h("span", { class: "chip source-error", title: status.error }, label + " — " + status.error)
        : h("span", { class: "chip source-ok" }, label + (status.count !== undefined ? " · " + status.count : ""));
    });
    fill(/** @type {HTMLElement} */ (bar.querySelector(".sources")),
      statuses.length ? statuses : h("span", { class: "muted" }, "Aucune source lue pour l'instant — « Rafraîchir »."));

    const visible = TechWatch.curate.search(context.items, context.settings, context.now, {
      query: filters.query, source: filters.source, days: filters.days,
      unreadOnly: filters.unreadOnly, savedOnly: filters.savedOnly, limit: 150,
    });
    const filtered = filters.query || filters.source || filters.days || filters.unreadOnly || filters.savedOnly;
    fill(/** @type {HTMLElement} */ (bar.querySelector(".results")),
      visible.length
        ? h("ul", { class: "items" }, visible.map((item) => itemRow(item, context)))
        : h("p", { class: "empty" }, context.busy.refresh ? "Lecture des sources…"
          : filtered ? "Aucun article ne correspond." : "Rien pour l'instant."));
  }

  // MARK: - Settings

  /**
   * A list of strings with a remove button each, and an input to add one.
   * @param {{ values: string[], placeholder: string, describe?: (value: string) => Child[],
   *           onAdd: (text: string) => Promise<string | null> | string | null, onRemove: (value: string) => void,
   *           name: string }} options
   */
  function listEditor(options) {
    const error = h("p", { class: "error", hidden: true });
    const input = /** @type {HTMLInputElement} */ (h("input", { type: "text", class: "wide", placeholder: options.placeholder, name: options.name }));
    const add = async () => {
      const text = input.value.trim();
      if (!text) return;
      error.hidden = true;
      const problem = await options.onAdd(text);
      if (problem) {
        error.textContent = problem;
        error.hidden = false;
      } else {
        input.value = "";
      }
    };
    input.addEventListener("keydown", (event) => { if (event.key === "Enter") void add(); });
    return h("div", {},
      h("ul", { class: "list" }, options.values.map((value) => h("li", {},
        h("span", { class: "grow" }, ...(options.describe ? options.describe(value) : [value])),
        h("button", { type: "button", class: "link", title: "Retirer", on: { click: () => options.onRemove(value) } }, "retirer")))),
      h("div", { class: "row" }, input,
        h("button", { type: "button", class: "ghost", dataset: { add: options.name }, on: { click: () => void add() } }, "Ajouter")),
      error);
  }

  /** The prompt's preview stays as the reader left it across redraws (a save redraws the settings). */
  let previewOpen = false;

  /** An article to preview the session prompt with, when the watch holds none yet. */
  const SAMPLE_ITEM = Object.freeze({
    id: "sample", source: "hn", sourceLabel: "Hacker News", title: "Swift 7 est sorti",
    url: "https://swift.org/blog/swift-7-released", discussionUrl: "https://news.ycombinator.com/item?id=1",
    publishedAt: 0, summary: "Les nouveautés du langage, du compilateur et du gestionnaire de paquets.",
  });

  /**
   * The prompt "→ session Claude" sends, as the reader's own template: the
   * text, its variables (a click inserts one where the caret is), a preview on
   * a real article, and the way back to the default.
   * @param {TechWatchTypes.ViewContext} context
   */
  function sessionPromptEditor(context) {
    const { settings, actions } = context;
    const { buildSessionPrompt, defaultSessionPrompt, SESSION_PROMPT_VARIABLES } = TechWatch.digest;
    const fallback = defaultSessionPrompt(settings.language);
    const custom = settings.sessionPrompt.trim() !== "";
    const area = /** @type {HTMLTextAreaElement} */ (h("textarea", {
      name: "sessionPrompt", class: "prompt", rows: "10", spellcheck: "false",
      value: custom ? settings.sessionPrompt : fallback,
    }));
    area.maxLength = TechWatch.settings.SESSION_PROMPT_MAX;
    /** @type {TechWatchTypes.Item} */
    const sample = context.items[0] || /** @type {any} */ (SAMPLE_ITEM);
    const preview = h("pre", { class: "preview" });
    const state = h("span", { class: "muted" });
    /** What the text means once stored: the default, typed again or emptied, is "no prompt of my own". */
    const stored = () => (area.value.trim() === "" || area.value.trim() === fallback.trim() ? "" : area.value);
    const refresh = () => {
      preview.textContent = buildSessionPrompt(sample, settings.language, stored());
      state.textContent = stored() === "" ? "Prompt par défaut" : "Prompt personnalisé";
    };
    const save = () => {
      const next = stored();
      if (next.trim() === settings.sessionPrompt.trim()) return;
      actions.updateSettings((draft) => { draft.sessionPrompt = next; });
    };
    /** A press on a button here must not take the caret out of the text. @param {Event} event */
    const keepCaret = (event) => event.preventDefault();
    area.addEventListener("input", refresh);
    area.addEventListener("blur", save);
    refresh();
    return h("div", { class: "prompt-editor" },
      area,
      h("div", { class: "row vars" },
        h("span", { class: "muted" }, "Variables :"),
        ...SESSION_PROMPT_VARIABLES.map((variable) => h("button", {
          type: "button", class: "chip var", title: "Insérer " + variable.label, dataset: { variable: variable.name },
          on: { mousedown: keepCaret, click: () => {
            const start = area.selectionStart ?? area.value.length;
            area.setRangeText("{{" + variable.name + "}}", start, area.selectionEnd ?? start, "end");
            area.focus();
            refresh();
          } },
        }, "{{" + variable.name + "}}"))),
      h("p", { class: "hint" }, "Une ligne dont les variables sont toutes vides est retirée : pas de ligne « Discussion » pour un article sans discussion."),
      h("div", { class: "row" },
        state,
        h("button", {
          type: "button", class: "ghost", dataset: { action: "reset-prompt" },
          on: { mousedown: keepCaret, click: () => {
            area.value = fallback;
            refresh();
            if (settings.sessionPrompt.trim() !== "") actions.updateSettings((draft) => { draft.sessionPrompt = ""; });
          } },
        }, "Rétablir le prompt par défaut")),
      h("details", { class: "card", open: previewOpen,
                     on: { toggle: (event) => { previewOpen = /** @type {HTMLDetailsElement} */ (event.target).open; } } },
        h("summary", {}, "Aperçu avec « " + TechWatch.text.clip(sample.title, 60) + " »"),
        preview));
  }

  /** The reader's profile, saved when the field loses focus. @param {TechWatchTypes.ViewContext} context */
  function profileEditor(context) {
    const area = /** @type {HTMLTextAreaElement} */ (h("textarea", {
      name: "profile", class: "prompt short", rows: "3", spellcheck: "true", value: context.settings.profile,
      placeholder: "Ex. : je développe une app macOS en Swift qui pilote des agents de code ; je suis Claude Code, MCP et SwiftUI.",
    }));
    area.maxLength = TechWatch.settings.PROFILE_MAX;
    area.addEventListener("blur", () => {
      if (area.value.trim() === context.settings.profile.trim()) return;
      context.actions.updateSettings((draft) => { draft.profile = area.value; });
    });
    return area;
  }

  /** @param {HTMLElement} container @param {TechWatchTypes.ViewContext} context */
  function renderSettings(container, context) {
    const { settings, actions } = context;
    const pad = (/** @type {number} */ n) => String(n).padStart(2, "0");
    /** @param {(draft: TechWatchTypes.Settings, value: string, input: HTMLInputElement) => void} apply */
    const onChange = (apply) => ({ change: (/** @type {Event} */ event) => {
      const input = /** @type {HTMLInputElement} */ (event.target);
      actions.updateSettings((draft) => apply(draft, input.value, input));
    } });
    /** @param {string} id @param {string} label @param {string[]} values @param {string} current @param {(draft: TechWatchTypes.Settings, value: string) => void} apply */
    const select = (id, label, values, current, apply) => h("label", {}, label,
      h("select", { name: id, on: onChange(apply) },
        values.map((value) => h("option", { value, selected: value === current }, value))));
    const feedGranted = (/** @type {string} */ host) =>
      context.grantedHosts.includes(host) || context.declaredHosts.includes(host);

    fill(container, h("div", { class: "settings" },
      h("h2", {}, "Le digest"),
      h("div", { class: "row" },
        h("label", {}, "Chaque matin à",
          h("input", { type: "time", name: "time", value: pad(settings.digestHour) + ":" + pad(settings.digestMinute),
                       on: onChange((draft, value) => {
                         const [hour, minute] = value.split(":").map(Number);
                         draft.digestHour = hour;
                         draft.digestMinute = minute;
                       }) })),
        select("language", "Langue", ["fr", "en"], settings.language, (draft, value) => { draft.language = /** @type {any} */ (value); }),
        select("model", "Modèle", ["haiku", "sonnet", "opus"], settings.model, (draft, value) => { draft.model = /** @type {any} */ (value); }),
        h("label", {}, "Articles au plus",
          h("input", { type: "number", name: "maxItems", min: "5", max: "60", value: String(settings.maxItems),
                       on: onChange((draft, value) => { draft.maxItems = Number(value); }) }))),
      h("p", { class: "hint" }, "Claude écrit le résumé avec votre compte Claude Code, sans aucun outil : il ne voit que les titres et extraits. Le coût compte sur votre forfait."),
      h("div", { class: "row" },
        h("label", {}, "Synthèse de la semaine",
          h("select", { name: "weeklyDay", on: onChange((draft, value) => { draft.weeklyDay = Number(value); }) },
            [["-1", "jamais"], ["1", "le lundi"], ["2", "le mardi"], ["3", "le mercredi"], ["4", "le jeudi"],
             ["5", "le vendredi"], ["6", "le samedi"], ["0", "le dimanche"]].map(([value, label]) =>
              h("option", { value, selected: String(settings.weeklyDay) === value }, label))))),
      h("p", { class: "hint" }, "Le jour dit, après le digest du matin, Claude relit les sept derniers digests et en tire les tendances."),

      h("h2", {}, "Votre profil"),
      h("p", { class: "hint" }, "Quelques lignes sur ce que vous faites : Claude met en avant ce qui touche votre stack et propose des choses à essayer."),
      profileEditor(context),

      h("h2", {}, "Session Claude"),
      h("p", { class: "hint" }, "Ce que Claude reçoit quand vous envoyez un article avec « → session Claude ». Loom vous le montre encore dans sa feuille de lancement, où vous pouvez le retoucher pour cette fois."),
      sessionPromptEditor(context),

      h("h2", {}, "Centres d'intérêt"),
      h("p", { class: "hint" }, "Mis en avant dans le tri et signalés à Claude."),
      listEditor({ name: "keyword", values: settings.keywords, placeholder: "swift, mcp, claude…",
                   onAdd: (text) => actions.editList("keywords", "add", text), onRemove: (value) => actions.editList("keywords", "remove", value) }),
      h("h2", {}, "Mots à ignorer"),
      listEditor({ name: "muted", values: settings.muted, placeholder: "crypto, nft…",
                   onAdd: (text) => actions.editList("muted", "add", text), onRemove: (value) => actions.editList("muted", "remove", value) }),

      h("h2", {}, "Hacker News"),
      h("div", { class: "row" },
        h("label", {}, h("input", { type: "checkbox", name: "hn", checked: settings.hn.enabled,
                                    on: onChange((draft, _value, input) => { draft.hn.enabled = input.checked; }) }), "Lire Hacker News"),
        h("label", {}, "Points au moins",
          h("input", { type: "number", name: "minPoints", min: "0", max: "2000", value: String(settings.hn.minPoints),
                       on: onChange((draft, value) => { draft.hn.minPoints = Number(value); }) })),
        h("label", {}, "Recherche",
          h("input", { type: "text", name: "hnQuery", placeholder: "(tout)", value: settings.hn.query,
                       on: onChange((draft, value) => { draft.hn.query = value; }) }))),

      h("h2", {}, "Releases GitHub"),
      listEditor({ name: "repo", values: settings.github.repos, placeholder: "owner/repo",
                   onAdd: (text) => actions.editList("repos", "add", text), onRemove: (value) => actions.editList("repos", "remove", value) }),
      h("div", { class: "row" },
        h("label", {}, "Jeton GitHub (optionnel, 60 requêtes/h sans)",
          h("input", { type: "password", name: "githubToken", placeholder: context.githubTokenSet ? "•••••• enregistré" : "ghp_…",
                       on: { change: (event) => {
                         const input = /** @type {HTMLInputElement} */ (event.target);
                         if (input.value.trim()) void actions.setGithubToken(input.value.trim());
                       } } })),
        context.githubTokenSet && h("button", { type: "button", class: "link", on: { click: () => void actions.setGithubToken(null) } }, "oublier le jeton")),

      h("h2", {}, "Reddit"),
      listEditor({ name: "subreddit", values: settings.reddit.subreddits, placeholder: "r/swift",
                   describe: (value) => ["r/" + value],
                   onAdd: (text) => actions.editList("subreddits", "add", text), onRemove: (value) => actions.editList("subreddits", "remove", value) }),

      h("h2", {}, "Lobsters"),
      h("div", { class: "row" },
        h("label", {}, h("input", { type: "checkbox", name: "lobsters", checked: settings.lobsters.enabled,
                                    on: onChange((draft, _value, input) => { draft.lobsters.enabled = input.checked; }) }), "Lire Lobsters")),
      listEditor({ name: "lobstersTag", values: settings.lobsters.tags, placeholder: "tag (vide : la une)",
                   onAdd: (text) => actions.editList("lobstersTags", "add", text), onRemove: (value) => actions.editList("lobstersTags", "remove", value) }),

      h("h2", {}, "dev.to"),
      listEditor({ name: "devtoTag", values: settings.devto.tags, placeholder: "tag : swift, ai, webdev…",
                   describe: (value) => ["#" + value],
                   onAdd: (text) => actions.editList("devtoTags", "add", text), onRemove: (value) => actions.editList("devtoTags", "remove", value) }),

      h("h2", {}, "Dépôts GitHub montants"),
      h("p", { class: "hint" }, "Les dépôts créés cette semaine qui gagnent déjà des étoiles — par langage, ou tous."),
      h("div", { class: "row" },
        h("label", {}, h("input", { type: "checkbox", name: "trending", checked: settings.trending.enabled,
                                    on: onChange((draft, _value, input) => { draft.trending.enabled = input.checked; }) }), "Suivre les dépôts montants"),
        h("label", {}, "Étoiles au moins",
          h("input", { type: "number", name: "minStars", min: "5", max: "5000", value: String(settings.trending.minStars),
                       on: onChange((draft, value) => { draft.trending.minStars = Number(value); }) }))),
      listEditor({ name: "language", values: settings.trending.languages, placeholder: "langage (vide : tous)",
                   onAdd: (text) => actions.editList("languages", "add", text), onRemove: (value) => actions.editList("languages", "remove", value) }),

      h("h2", {}, "Flux RSS / Atom"),
      h("p", { class: "hint" }, "Loom vous demande d'autoriser chaque nouveau site. Une page web qui annonce son flux convient aussi."),
      listEditor({ name: "feed", values: settings.feeds.map((feed) => feed.url), placeholder: "https://exemple.com/feed.xml",
                   describe: (url) => {
                     const feed = settings.feeds.find((candidate) => candidate.url === url);
                     const host = feed ? feed.host : url;
                     const status = context.state.sources["rss:" + url];
                     return [
                       h("a", { href: url }, feed ? feed.title : url), " ",
                       h("span", { class: "muted" }, host),
                       !feedGranted(host) && h("span", { class: "warn" }, " · accès retiré "),
                       !feedGranted(host) && h("button", { type: "button", class: "link", on: { click: () => void actions.regrant(host) } }, "redemander"),
                       status?.error && feedGranted(host) && h("span", { class: "error" }, " · " + status.error),
                     ];
                   },
                   onAdd: (text) => actions.addFeed(text), onRemove: (value) => actions.removeFeed(value) })));
  }

  TechWatch.view = Object.freeze({ h, renderDigest, renderItems, renderSettings, ago, when });
})();
