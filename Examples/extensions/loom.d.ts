// Types of `window.loom`, the SDK Loom injects into every extension page
// (bridge version 1 — ADR-0011, docs/extensions.md). Reference it from a
// checked JavaScript file with:
//   /// <reference path="../loom.d.ts" />

declare namespace Loom {
  type ErrorCode =
    | "invalidRequest"
    | "unknownMethod"
    | "invalidParams"
    | "forbidden"
    | "notFound"
    | "conflict"
    | "network"
    | "tooLarge"
    | "internalError"
    | "unavailable"
    | "timeout";

  interface LoomError extends Error {
    readonly name: "LoomError";
    readonly code: ErrorCode | string;
  }

  interface Theme {
    isLight: boolean;
    /** The 16 palette tokens by name, as `#RRGGBB` — also set as `--loom-<kebab-name>` CSS variables. */
    tokens: Record<string, string>;
  }

  interface Info {
    loomApi: number;
    appVersion: string;
    extensionId: string;
    theme: Theme;
  }

  interface Project {
    id: string;
    name: string;
  }

  type SessionState =
    | "draft"
    | "starting"
    | "working"
    | "needs_input"
    | "idle"
    | "completed"
    | "failed"
    | "interrupted"
    | "archived";

  interface Session {
    id: string;
    title: string;
    state: SessionState | string;
    projectID?: string;
    branch?: string;
    worktreePath?: string;
    badges: string[];
    /** ISO 8601. */
    createdAt: string;
  }

  interface LaunchOptions {
    /** A project id from `loom.projects.list()`; the user can change it in the sheet. */
    projectId?: string;
    /** What claude starts with. Shown, editable, in Loom's confirmation sheet. */
    prompt: string;
    title?: string;
    badges?: string[];
    placement?: "worktree" | "folder";
  }

  interface LaunchResult {
    /** False when the user cancelled. */
    launched: boolean;
    sessionId?: string;
  }

  interface FetchInit {
    method?: "GET" | "HEAD" | "POST" | "PUT" | "PATCH" | "DELETE";
    headers?: Record<string, string>;
    /** A string is sent as is; anything else as JSON. */
    body?: unknown;
  }

  interface FetchResponse {
    status: number;
    ok: boolean;
    url: string;
    /** Lowercased names. */
    headers: Record<string, string>;
    body: string;
    bodyEncoding: "utf8" | "base64";
    text(): string;
    json(): any;
  }

  interface StatusOptions {
    /** One line, 24 characters at most — "🍅". */
    text?: string;
    /** Loom counts down to this instant itself (ms since 1970, or a Date). */
    countdownTo?: number | Date;
    tooltip?: string;
  }

  interface OverlayOptions {
    /** An .html file of the extension, e.g. "break.html". */
    page: string;
    /** When Loom takes it down by itself (ms since 1970, or a Date) — an hour at most. */
    until?: number | Date;
    /** The label of Loom's own dismiss button. Default "Dismiss". */
    dismissLabel?: string;
  }

  interface Alarm {
    name: string;
    /** ms since 1970. */
    scheduledTime: number;
  }

  interface ClaudeCompleteOptions {
    prompt: string;
    /** Replaces Claude Code's system prompt for this run. */
    system?: string;
    /** Absent: the user's default model. */
    model?: "haiku" | "sonnet" | "opus";
    /** Clamped to 10 s … 5 min; default 2 min. */
    timeoutMs?: number;
  }

  interface ClaudeCompletion {
    text: string;
    model?: string;
    /** As claude counts it — on the user's plan. */
    costUsd?: number;
    durationMs: number;
    /** Cut to 100 000 characters. */
    truncated: boolean;
  }

  interface HostsGrant {
    granted: string[];
    denied: string[];
  }

  interface HostsList {
    /** The manifest's `network`. */
    declared: string[];
    /** What the user granted at use. */
    granted: string[];
  }

  interface EventPayloads {
    "theme.changed": Theme;
    "sessions.changed": { sessions: Session[] };
    "session.stateChanged": { sessionId: string; state: SessionState | string; previous: string | null };
    command: { id: string };
    alarm: Alarm;
    "overlay.dismissed": { reason: "user" | "timeout" | "extension" | "replaced"; page: string };
    /** The user revoked hosts in Settings; `granted` is what is left. */
    "network.changed": { granted: string[] };
    /** An agent called one of the tools the manifest declares (ADR-0031). `loom.tools.handle` answers it. */
    "tool.call": { callId: string; name: string; arguments: Record<string, unknown> };
  }

  /**
   * Answers one tool of `contributes.tools` (needs `"agents": true`). What it
   * returns — JSON, 256 KB at most; a string reads as Markdown to the agent —
   * goes back to the agent; what it throws becomes the agent's error.
   */
  type ToolHandler = (args: Record<string, any>, call: { callId: string; name: string }) => unknown | Promise<unknown>;

  interface SDK {
    readonly apiVersion: 1;
    readonly extensionId: string | null;
    readonly theme: Theme;
    readonly LoomError: new (code: string, message: string) => LoomError;

    call(method: string, params?: unknown): Promise<any>;
    on<K extends keyof EventPayloads>(name: K, callback: (payload: EventPayloads[K]) => void): () => void;
    on(name: "*", callback: (name: string, payload: unknown) => void): () => void;
    info(): Promise<Info>;

    projects: {
      /** Needs `"projects": ["read"]`. */
      list(): Promise<Project[]>;
    };
    sessions: {
      /** Needs `"sessions": ["read"]`. */
      list(options?: { includeArchived?: boolean }): Promise<Session[]>;
      get(sessionId: string): Promise<Session>;
      /** Brings a live session on screen. */
      open(sessionId: string): Promise<void>;
      /** Needs `"sessions": ["launch"]`, and the extension on screen. The user confirms in Loom. */
      launch(options: LaunchOptions): Promise<LaunchResult>;
    };
    http: {
      /** Needs the host in `"network"`. HTTPS only, no cookies. */
      fetch(url: string, init?: FetchInit): Promise<FetchResponse>;
    };
    secrets: {
      get(key: string): Promise<string | null>;
      set(key: string, value: string): Promise<void>;
      delete(key: string): Promise<void>;
    };
    storage: {
      get<T = unknown>(key: string): Promise<T | null>;
      set(key: string, value: unknown): Promise<void>;
      delete(key: string): Promise<void>;
    };
    ui: {
      /** Opens an https URL in the user's browser. */
      openExternal(url: string): Promise<void>;
      /** Needs `"ui": ["status"]`. A string, options, or null to clear. */
      setStatus(status: string | StatusOptions | null): Promise<void>;
      /** Needs `"ui": ["overlay"]`. Shows one of the extension's pages over the whole window. */
      presentOverlay(options: OverlayOptions): Promise<void>;
      dismissOverlay(): Promise<void>;
    };
    alarms: {
      /** Fired by Loom's clock, even when the page is hidden. Replaces an alarm of the same name. */
      create(name: string, options: { when?: number | Date; delayMs?: number }): Promise<Alarm>;
      clear(name: string): Promise<void>;
      list(): Promise<Alarm[]>;
    };
    claude: {
      /**
       * Needs `"claude": ["complete"]`. Text only, with the user's Claude Code
       * account — no tools, no files. One run at a time per extension, 30 an
       * hour. Fails with `unavailable` (no claude, logged out) or `timeout`.
       */
      complete(options: ClaudeCompleteOptions | string): Promise<ClaudeCompletion>;
    };
    network: {
      /**
       * Needs `"optionalNetwork": true`, and the extension on screen. Hosts or
       * https URLs; the user approves each in Loom's sheet.
       */
      request(hosts: string | string[]): Promise<HostsGrant>;
      granted(): Promise<HostsList>;
      revoke(hosts: string | string[]): Promise<void>;
    };
    tools: {
      /** Registers the handler of a declared tool; returns what unregisters it. */
      handle(name: string, handler: ToolHandler): () => void;
    };
  }
}

interface Window {
  readonly loom: Loom.SDK;
}

declare const loom: Loom.SDK;
