import AppKit
import LoomCore
import Observation
import SwiftUI

// MARK: - Tokens

/// The 16 colours a palette is made of, as `#RRGGBB` — what a theme file
/// carries, what an import produces, what a palette is built from. And,
/// for a theme that brings its own (a tweakcn import), the variant's
/// design: radius, spacing, fonts, edges and shadow (ADR-0022).
public struct ThemeTokens: Codable, Equatable, Sendable, Hashable {
    public var background: String
    public var contentBackground: String
    public var surface: String
    public var surfaceRaised: String
    public var cardBorder: String
    public var accent: String
    public var accentText: String
    public var primaryText: String
    public var secondaryText: String
    public var mutedText: String
    public var branch: String
    public var danger: String
    public var groupHeader: String
    public var stateWorking: String
    public var stateNeedsInput: String
    public var stateIdle: String
    /// What the variant says beyond its colours; nil draws the charter.
    public var design: ThemeDesign?

    public init(background: String, contentBackground: String, surface: String,
                surfaceRaised: String, cardBorder: String, accent: String, accentText: String,
                primaryText: String, secondaryText: String, mutedText: String, branch: String,
                danger: String, groupHeader: String, stateWorking: String,
                stateNeedsInput: String, stateIdle: String, design: ThemeDesign? = nil) {
        self.background = background
        self.contentBackground = contentBackground
        self.surface = surface
        self.surfaceRaised = surfaceRaised
        self.cardBorder = cardBorder
        self.accent = accent
        self.accentText = accentText
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.mutedText = mutedText
        self.branch = branch
        self.danger = danger
        self.groupHeader = groupHeader
        self.stateWorking = stateWorking
        self.stateNeedsInput = stateNeedsInput
        self.stateIdle = stateIdle
        self.design = design
    }

    /// Every token, in a stable order — for validation and previews.
    public var all: [String] {
        [background, contentBackground, surface, surfaceRaised, cardBorder, accent, accentText,
         primaryText, secondaryText, mutedText, branch, danger, groupHeader,
         stateWorking, stateNeedsInput, stateIdle]
    }

    /// `#RRGGBB` (or `#RGB`) → sRGB components in 0…1. nil when malformed.
    public static func rgb(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        if value.count == 3 { value = value.map { "\($0)\($0)" }.joined() }
        guard value.count == 6, let number = UInt32(value, radix: 16) else { return nil }
        return (Double((number >> 16) & 0xFF) / 255,
                Double((number >> 8) & 0xFF) / 255,
                Double(number & 0xFF) / 255)
    }

    /// Components in 0…1 → `#RRGGBB`, clamped.
    public static func hex(red: Double, green: Double, blue: Double) -> String {
        func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// Linear blend of two hex colours (`amount` of `other`).
    public static func mix(_ hex: String, with other: String, amount: Double) -> String {
        guard let a = rgb(hex), let b = rgb(other) else { return hex }
        let t = min(max(amount, 0), 1)
        return Self.hex(red: a.red + (b.red - a.red) * t,
                        green: a.green + (b.green - a.green) * t,
                        blue: a.blue + (b.blue - a.blue) * t)
    }

    /// Relative luminance — what decides whether a background reads as light.
    public static func luminance(_ hex: String) -> Double {
        guard let c = rgb(hex) else { return 0 }
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    public var isLight: Bool { Self.luminance(background) > 0.4 }

    /// The tokens with only the colours of their design: the edges stay,
    /// the radius, spacing, fonts, letter-spacing and shadow go.
    public var colorsOnly: ThemeTokens {
        var tokens = self
        tokens.design = design?.colors
        return tokens
    }

    /// The WCAG contrast of two colours, from 1 (the same) to 21.
    public static func contrast(_ hex: String, _ other: String) -> Double {
        let a = luminance(hex), b = luminance(other)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// `hex` as it is when it stands at `minimum` to 1 against every
    /// ground; else moved toward `ink`, a step at a time, until it does.
    static func legible(_ hex: String, on grounds: [String], minimum: Double,
                        toward ink: String, step: Double = 0.05) -> String {
        var result = hex
        var amount = 0.0
        while amount < 1, grounds.contains(where: { contrast(result, $0) < minimum }) {
            amount = min(1, amount + step)
            result = mix(hex, with: ink, amount: amount)
        }
        return result
    }

    /// The accent as an ink: the colour of an active tab's label, of a
    /// link, of a selected row's icon. A shadcn page fills with `--primary`
    /// and writes on it; Loom also writes in it — and a theme whose primary
    /// is a mid grey made every active item dimmer than its neighbours.
    /// Under an imported theme it reads at 4.5 to 1 at least, lightened or
    /// darkened no further than that, its hue kept; the charter's is the
    /// accent.
    public var accentInk: String {
        guard design != nil else { return accent }
        // A primary without a hue (shadcn's own near-black, mono's grey)
        // has nothing to tell an active label by but its strength: it is
        // written in the text colour, as shadcn writes an active item
        // (`text-accent-foreground`).
        if let c = Self.rgb(accent), max(c.red, c.green, c.blue) - min(c.red, c.green, c.blue) < 0.08 {
            return primaryText
        }
        let grounds = [background, contentBackground, surface]
        return Self.legible(accent, on: grounds, minimum: 4.5, toward: inkPole)
    }

    /// Black on a light page, white on a dark one: where a coloured label
    /// goes to be read without losing its hue.
    var inkPole: String { Self.luminance(contentBackground) > 0.4 ? "#000000" : "#FFFFFF" }

    /// The tokens as the app can be read with them.
    ///
    /// `surfaceRaised` is brought back to the surfaces' side: a raised
    /// surface is a step above `surface`, never its opposite. Some imported
    /// themes (tweakcn's Claude) carry a near-white chip colour in a dark
    /// variant; painted under dark-theme text it hid the editors, tabs and
    /// hovers that sit on it.
    ///
    /// An imported theme (one with a design — the charter's palettes are
    /// what they are) then gets what its own page never needed: Loom writes
    /// labels in colours a shadcn page only fills with. A branch name in a
    /// chart's yellow on a white card, a tertiary text at 2 to 1, a
    /// selection filled with the very colour of the sidebar under it —
    /// each is moved toward the text colour, no further than it takes to
    /// be told from its ground.
    public var sanitized: ThemeTokens {
        var tokens = self
        if abs(Self.luminance(surfaceRaised) - Self.luminance(surface)) > 0.4 {
            tokens.surfaceRaised = Self.mix(surface, with: primaryText, amount: 0.07)
        }
        guard design != nil else { return tokens }
        let grounds = [tokens.background, tokens.contentBackground, tokens.surface]
        func label(_ hex: String, _ minimum: Double) -> String {
            Self.legible(hex, on: grounds, minimum: minimum, toward: primaryText)
        }
        // A colour that means something keeps its hue: darkened or
        // lightened, not drawn toward a text colour that may be tinted — a
        // pale red must still read as red.
        func signal(_ hex: String, _ minimum: Double) -> String {
            Self.legible(hex, on: grounds, minimum: minimum, toward: inkPole)
        }
        tokens.secondaryText = label(secondaryText, 3.5)
        tokens.mutedText = label(mutedText, 3)
        tokens.branch = signal(branch, 4.5)
        tokens.danger = signal(danger, 4.5)
        tokens.groupHeader = signal(groupHeader, 3)
        // The fill of a selection, a chip, a track: told from all it lies on.
        tokens.surfaceRaised = Self.legible(tokens.surfaceRaised, on: grounds, minimum: 1.06,
                                            toward: primaryText, step: 0.02)
        // An edge the very colour of what it borders — a theme that parts
        // its panels by shadow alone, where Loom parts them by a rule. Only
        // that one: a faint edge that can be seen (1.1 to 1 is common) is
        // the theme's own, and stays.
        func edge(_ hex: String) -> String {
            guard Self.rgb(hex) != nil,
                  grounds.contains(where: { Self.contrast(hex, $0) < 1.04 }) else { return hex }
            return Self.legible(hex, on: grounds, minimum: 1.12, toward: primaryText, step: 0.02)
        }
        tokens.cardBorder = edge(cardBorder)
        tokens.design?.border = design?.border.map(edge)
        tokens.design?.input = design?.input.map(edge)
        return tokens
    }
}

// MARK: - Palette

/// A complete set of UI tokens as SwiftUI colours. `DefaultTheme` proxies the
/// ACTIVE palette — hundreds of call sites stay untouched, and because views
/// read it through the observable store, switching re-renders everything live.
public struct ThemePalette: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let isLight: Bool
    public let tokens: ThemeTokens

    public let background: Color
    public let contentBackground: Color
    public let surface: Color
    public let surfaceRaised: Color
    public let cardBorder: Color
    public let accent: Color
    /// The accent where it is written with, not filled with (`ThemeTokens.accentInk`).
    public let accentInk: Color
    public let accentText: Color
    public let primaryText: Color
    public let secondaryText: Color
    public let mutedText: Color
    public let branch: Color
    public let danger: Color
    public let groupHeader: Color
    public let stateWorking: Color
    public let stateNeedsInput: Color
    public let stateIdle: Color

    /// The variant's design — what `radius(_:)`, `space(_:)`, `font(…)` and
    /// `tracking(_:)` answer from; nil draws the charter.
    public let design: ThemeDesign?
    /// Edges. The charter's hairlines — the text colour at 8, 13 and 21 % —
    /// unless the theme has a border of its own: then `--border` as is, and
    /// for the two stronger ones that border one and two steps towards the
    /// text. (`--input` is a field's edge, `fieldLine`: in real themes it
    /// can be the card's own colour, no edge for anything else.)
    public let line: Color
    public let line2: Color
    public let line3: Color
    /// The edge of a text field: the charter's hairline, or the theme's
    /// `--input` — what shadcn's Input is bordered with.
    public let fieldLine: Color
    /// Row washes, hover then selection: 2.5 and 4.5 % of the text colour,
    /// or — a theme with a design — shadcn's own `muted/50` and `muted`.
    public let wash: Color
    public let wash2: Color

    public init(name: String, isLight: Bool, tokens: ThemeTokens) {
        let tokens = tokens.sanitized
        self.name = name
        self.isLight = isLight
        self.tokens = tokens
        background = Self.color(tokens.background)
        contentBackground = Self.color(tokens.contentBackground)
        surface = Self.color(tokens.surface)
        surfaceRaised = Self.color(tokens.surfaceRaised)
        cardBorder = Self.color(tokens.cardBorder)
        accent = Self.color(tokens.accent)
        accentInk = Self.color(tokens.accentInk)
        accentText = Self.color(tokens.accentText)
        primaryText = Self.color(tokens.primaryText)
        secondaryText = Self.color(tokens.secondaryText)
        mutedText = Self.color(tokens.mutedText)
        branch = Self.color(tokens.branch)
        danger = Self.color(tokens.danger)
        groupHeader = Self.color(tokens.groupHeader)
        stateWorking = Self.color(tokens.stateWorking)
        stateNeedsInput = Self.color(tokens.stateNeedsInput)
        stateIdle = Self.color(tokens.stateIdle)

        design = tokens.design
        let text = Self.color(tokens.primaryText)
        let raised = Self.color(tokens.surfaceRaised)
        let border = tokens.design?.border.flatMap(Self.validHex)
        let input = tokens.design?.input.flatMap(Self.validHex) ?? border
        let edge = border.map(Self.color) ?? text.opacity(0.08)
        line = edge
        fieldLine = input.map(Self.color) ?? edge
        // The charter's steps (8, 13 and 21 % of the text) from the theme's
        // own edge: the same distance further toward the text.
        line2 = border.map { Self.color(ThemeTokens.mix($0, with: tokens.primaryText, amount: 0.06)) }
            ?? text.opacity(0.13)
        line3 = border.map { Self.color(ThemeTokens.mix($0, with: tokens.primaryText, amount: 0.14)) }
            ?? text.opacity(0.21)
        wash = tokens.design == nil ? text.opacity(0.025) : raised.opacity(0.5)
        wash2 = tokens.design == nil ? text.opacity(0.045) : raised
    }

    /// A `#RRGGBB` that reads as one, else nil: a hand-written file may hold anything.
    private static func validHex(_ hex: String) -> String? {
        ThemeTokens.rgb(hex) == nil ? nil : hex
    }

    public static func color(_ hex: String) -> Color {
        guard let c = ThemeTokens.rgb(hex) else { return .clear }
        return Color(red: c.red, green: c.green, blue: c.blue)
    }

    /// Every variant of every built-in family — the flat list the pickers
    /// used to read, kept for the call sites that still do.
    public static var all: [ThemePalette] {
        ThemeFamily.builtins.flatMap { [$0.palette(dark: true), $0.palette(dark: false)] }
    }
}

// MARK: - Family: one theme, a light and a dark variant

/// A theme as the user picks it: one name, two variants. The app shows the
/// one matching its appearance; the other is a system switch away.
public struct ThemeFamily: Identifiable, Codable, Equatable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    public var light: ThemeTokens
    public var dark: ThemeTokens
    /// The variants' own names when they have one ("Catppuccin Latte",
    /// "Alucard"); nil reads "<name> Light" / "<name> Dark".
    public var lightName: String?
    public var darkName: String?
    public var isBuiltIn: Bool
    /// How documents Loom writes in this theme look beyond colours — a
    /// workflow's artifact (ADR-0017): fonts, corner radius, logo. Optional:
    /// the app itself never reads it.
    public var document: ThemeDocumentStyle?
    /// The user's switch for a theme that brings a design (ADR-0022): on,
    /// only its colours are followed — edges included — and the radius,
    /// spacing, fonts, letter-spacing and shadow stay the charter's. The
    /// design is kept, so the switch goes both ways.
    public var colorsOnly: Bool

    public init(name: String, light: ThemeTokens, dark: ThemeTokens,
                lightName: String? = nil, darkName: String? = nil, isBuiltIn: Bool = false,
                document: ThemeDocumentStyle? = nil, colorsOnly: Bool = false) {
        self.name = name
        self.light = light
        self.dark = dark
        self.lightName = lightName
        self.darkName = darkName
        self.isBuiltIn = isBuiltIn
        self.document = document
        self.colorsOnly = colorsOnly
    }

    /// Files written by hand or by an older Loom may omit the optional keys.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        light = try container.decode(ThemeTokens.self, forKey: .light)
        dark = try container.decode(ThemeTokens.self, forKey: .dark)
        lightName = try container.decodeIfPresent(String.self, forKey: .lightName)
        darkName = try container.decodeIfPresent(String.self, forKey: .darkName)
        // A file on disk is the user's by definition.
        isBuiltIn = false
        document = try container.decodeIfPresent(ThemeDocumentStyle.self, forKey: .document)
        colorsOnly = try container.decodeIfPresent(Bool.self, forKey: .colorsOnly) ?? false
    }

    /// Whether the family brings more than colours — a radius, a spacing,
    /// fonts, a letter-spacing or a shadow: what `colorsOnly` turns off.
    public var hasDesign: Bool {
        [light, dark].contains { $0.design != nil && $0.design != $0.design?.colors }
    }

    public var variantLightName: String { lightName ?? name + " Light" }
    public var variantDarkName: String { darkName ?? name + " Dark" }

    public func palette(dark: Bool) -> ThemePalette {
        let variant = dark ? self.dark : light
        return ThemePalette(name: dark ? variantDarkName : variantLightName, isLight: !dark,
                            tokens: colorsOnly ? variant.colorsOnly : variant)
    }

    /// `palette(dark:)`, built once per family and variant: a palette goes
    /// through the legibility pass (`sanitized`), a few hundred contrast
    /// sums — and the Settings' theme grid asks for two per card, on every
    /// pass. Keyed on the whole family: a theme re-imported under the same
    /// name has other tokens, and gets its own palette.
    @MainActor
    public func cachedPalette(dark: Bool) -> ThemePalette {
        let key = PaletteMemo.Key(family: self, dark: dark)
        if let cached = PaletteMemo.palettes[key] { return cached }
        // A theme edited over and over leaves its old versions behind:
        // dropped all at once, past what the gallery and the user's own hold.
        if PaletteMemo.palettes.count >= 256 { PaletteMemo.palettes.removeAll() }
        let built = palette(dark: dark)
        PaletteMemo.palettes[key] = built
        return built
    }

    /// A family name, or a variant's name (what the settings stored before
    /// families existed: "Tokyo Night", "Solarized Light"…) → the family.
    public static func resolve(_ name: String, in families: [ThemeFamily]) -> ThemeFamily? {
        families.first { $0.name == name }
            ?? families.first { $0.variantDarkName == name || $0.variantLightName == name }
    }

    /// A file name for the family: lowercase, dashes, ASCII.
    public var slug: String {
        let allowed = name.lowercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        let collapsed = String(allowed).split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "theme" : collapsed
    }
}

/// The palettes `ThemeFamily.cachedPalette(dark:)` built.
@MainActor
private enum PaletteMemo {
    struct Key: Hashable {
        let family: ThemeFamily
        let dark: Bool
    }

    static var palettes: [Key: ThemePalette] = [:]
}

/// A theme's look in a document (an artifact): what colours alone do not
/// say. Every field is optional; the document falls back on its own.
public struct ThemeDocumentStyle: Codable, Equatable, Sendable, Hashable {
    /// CSS font stacks.
    public var fontSans: String?
    public var fontMono: String?
    /// A stylesheet that loads the fonts (Google Fonts) — the one remote
    /// resource a document may fetch.
    public var fontsURL: String?
    /// Cards' corner radius, CSS (`16px`).
    public var radius: String?
    /// The logo, inline SVG markup.
    public var logoSVG: String?
    /// CSS appended after the document's own.
    public var extraCSS: String?

    public init(fontSans: String? = nil, fontMono: String? = nil, fontsURL: String? = nil,
                radius: String? = nil, logoSVG: String? = nil, extraCSS: String? = nil) {
        self.fontSans = fontSans
        self.fontMono = fontMono
        self.fontsURL = fontsURL
        self.radius = radius
        self.logoSVG = logoSVG
        self.extraCSS = extraCSS
    }

    public var isEmpty: Bool {
        [fontSans, fontMono, fontsURL, radius, logoSVG, extraCSS]
            .allSatisfy { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// What a family followed for its colours only keeps of its document
    /// style: the logo and the extra CSS. The fonts and the radius are the
    /// theme's design: a report keeps Loom's own, like the app.
    public var colorsOnly: ThemeDocumentStyle {
        ThemeDocumentStyle(logoSVG: logoSVG, extraCSS: extraCSS)
    }

    /// Only Google Fonts' stylesheet host is accepted for `fontsURL`.
    public static func isAllowedFontsURL(_ text: String) -> Bool {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return url.scheme == "https" && url.host == "fonts.googleapis.com"
    }
}

/// The user's families on disk (THM-06): one JSON per family under
/// `themes/`. Disposable: an unreadable file is skipped, never an error.
public struct ThemeFamilyStore: Sendable {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func load() -> [ThemeFamily] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                   includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(ThemeFamily.self, from: data)
            }
    }

    public func save(_ family: ThemeFamily) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(family).write(to: url(for: family), options: .atomic)
    }

    public func delete(_ family: ThemeFamily) {
        try? FileManager.default.removeItem(at: url(for: family))
    }

    public func url(for family: ThemeFamily) -> URL {
        directory.appendingPathComponent(family.slug + ".json")
    }
}

// MARK: - Appearance

/// Whether the app follows macOS, or is forced light or dark.
public enum AppearanceMode: String, CaseIterable, Sendable, Identifiable {
    case system, light, dark
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

// MARK: - Store

/// The single source of the ACTIVE palette. Views read it through
/// `DefaultTheme`'s computed tokens — observation makes switching live. The
/// palette is the chosen family's variant for the current appearance:
/// macOS's when following the system, else the forced one.
@Observable
@MainActor
public final class ThemeStore {
    public static let shared = ThemeStore()

    public private(set) var palette: ThemePalette
    /// The user's own families, from `themes/` — after the built-ins.
    public private(set) var customFamilies: [ThemeFamily] = []
    public private(set) var systemIsDark: Bool
    public private(set) var appearanceMode: AppearanceMode

    private static let globalKey = "loom.theme.global"
    private static let projectsKey = "loom.theme.projects"
    private static let appearanceKey = "loom.theme.appearance"

    @ObservationIgnored private var familyStore: ThemeFamilyStore?
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    /// The project the palette was last applied for — replayed when the
    /// appearance flips under it.
    @ObservationIgnored private var contextProjectID: ProjectID?
    /// Called when what a project's palette resolves to may have changed —
    /// a theme, an override, the appearance, the families — never on a mere
    /// focus change. Claude Code's theme files follow it (ADR-0013).
    @ObservationIgnored public var onInputsChanged: (() -> Void)?

    private init() {
        let isDark = Self.currentSystemIsDark()
        let mode = AppearanceMode(rawValue: UserDefaults.standard
            .string(forKey: Self.appearanceKey) ?? "") ?? .system
        let saved = UserDefaults.standard.string(forKey: Self.globalKey) ?? ThemeFamily.loom.name
        let family = ThemeFamily.resolve(saved, in: ThemeFamily.builtins + ThemeFamily.gallery) ?? .loom

        systemIsDark = isDark
        appearanceMode = mode
        palette = family.palette(dark: Self.resolveIsDark(mode: mode,
                                                          systemIsDark: isDark))
        // KVO on the app's effective appearance: what changes when the user
        // flips macOS (or its schedule does) while Loom runs.
        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance,
                                                             options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.systemAppearanceChanged() }
        }
    }

    /// Where the user's families live. Called once, at launch, by the app —
    /// the store itself has no idea where the support directory is.
    public func configure(themesDirectory: URL) {
        // The fonts fetched for imported themes are registered first: the
        // first frame of a theme that names one is drawn with it.
        ThemeFonts.shared.configure(directory: themesDirectory.appendingPathComponent("fonts"))
        let store = ThemeFamilyStore(directory: themesDirectory)
        familyStore = store
        customFamilies = store.load()
        apply(projectID: contextProjectID)
        // The theme in use may name fonts this Mac does not have (a theme
        // file brought from another one): fetched in the background, drawn
        // when they arrive. Only the theme in use — the others ask nothing.
        ensureFonts(ofFamilyNamed: globalFamilyName)
    }

    /// The font stacks a family draws with: the sans and the mono of its
    /// two designs (no view writes in the serif) — none for a family
    /// followed for its colours only: nothing is fetched for it.
    nonisolated static func fontStacks(of family: ThemeFamily) -> [String] {
        guard !family.colorsOnly else { return [] }
        return [family.light.design, family.dark.design].flatMap { design in
            [design?.fontSans, design?.fontMono].compactMap { $0 }
        }
    }

    /// Fetches, in the background, the fonts a family of the user's names
    /// and this Mac does not have.
    private func ensureFonts(ofFamilyNamed name: String) {
        // The gallery's themes name fonts too, like an imported one.
        guard let family = families.first(where: { $0.name == name }), family != .loom else { return }
        let stacks = Self.fontStacks(of: family)
        guard !stacks.isEmpty else { return }
        Task { await ThemeFonts.shared.ensure(stacks: stacks) }
    }

    /// Makes a family's fonts drawable — installed, or fetched from Google
    /// Fonts as tweakcn's editor does — and, for a family whose document
    /// style names fonts without saying where to load them, points its
    /// reports at the same families on Google Fonts.
    public func withFonts(_ family: ThemeFamily) async -> ThemeFamily {
        let fonts = ThemeFonts.shared
        await fonts.ensure(stacks: Self.fontStacks(of: family))
        var family = family
        if var document = family.document, (document.fontsURL ?? "").isEmpty {
            let stacks = [document.fontSans, document.fontMono].compactMap { $0 }
            let fetched = fonts.fetchedFamilies(in: stacks)
            if !fetched.isEmpty, let url = GoogleFonts.stylesheetURL(families: fetched) {
                document.fontsURL = url.absoluteString
                family.document = document
            }
        }
        return family
    }

    // MARK: Families

    /// The classics, the gallery, then the user's. A gallery theme saved by
    /// the user (followed for its colours only) is the user's from then on.
    public var families: [ThemeFamily] {
        let own = Set(customFamilies.map(\.name))
        return ThemeFamily.builtins + ThemeFamily.gallery.filter { !own.contains($0.name) } + customFamilies
    }

    public func family(named name: String) -> ThemeFamily? {
        ThemeFamily.resolve(name, in: families)
    }

    /// Adds (or replaces, same name) a family and writes it to disk.
    public func addFamily(_ family: ThemeFamily) throws {
        var stored = family
        stored.isBuiltIn = false
        try familyStore?.save(stored)
        // In place: a family saved again keeps its card where it was.
        if let index = customFamilies.firstIndex(where: { $0.name == stored.name }) {
            customFamilies[index] = stored
        } else {
            customFamilies.append(stored)
        }
        apply(projectID: contextProjectID)
        onInputsChanged?()
        // The theme in use, saved again: it may name fonts this Mac lacks.
        if stored.name == globalFamilyName { ensureFonts(ofFamilyNamed: stored.name) }
    }

    /// A family of the user's followed whole, or for its colours only
    /// (ADR-0022), saved with the choice. Turned whole, it gets what an
    /// import gives a whole theme: its fonts, and its reports' stylesheet.
    public func setColorsOnly(_ colorsOnly: Bool, for family: ThemeFamily) throws {
        var updated = family
        updated.colorsOnly = colorsOnly
        try addFamily(updated)
        guard !colorsOnly else { return }
        Task {
            let fetched = await withFonts(updated)
            // Unless it changed again meanwhile.
            guard fetched != updated,
                  customFamilies.first(where: { $0.name == updated.name }) == updated else { return }
            try? addFamily(fetched)
        }
    }

    /// Removes a user family; the global theme and any project pointing at it
    /// fall back to the default.
    public func removeFamily(_ family: ThemeFamily) {
        guard !family.isBuiltIn else { return }
        familyStore?.delete(family)
        customFamilies.removeAll { $0.name == family.name }
        if globalFamilyName == family.name { setGlobalTheme(ThemeFamily.loom.name) }
        var map = overrides()
        for (key, value) in map where value == family.name { map[key] = nil }
        UserDefaults.standard.set(map, forKey: Self.projectsKey)
        apply(projectID: contextProjectID)
        onInputsChanged?()
    }

    /// A tweakcn theme, from what the user pasted: its CSS export, parsed
    /// here; or a name / URL, fetched from tweakcn's registry. Always the
    /// whole theme — how much of it Loom follows is chosen later, where the
    /// theme is picked (`setColorsOnly`). The family comes back as soon as
    /// it is read, unsaved and without its fonts: the caller previews it,
    /// asks `withFonts` for them — they redraw the preview as they arrive —
    /// then saves it.
    public func importTweakcn(_ input: String) async throws -> ThemeFamily {
        try await readTweakcn(input)
    }

    private func readTweakcn(_ input: String) async throws -> ThemeFamily {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if TweakcnImport.looksLikeCSS(text) {
            let (light, dark) = try TweakcnImport.parseCSS(text)
            return TweakcnImport.family(named: "Imported theme", light: light, dark: dark)
        }
        let candidates = TweakcnImport.registryURLs(for: text)
        guard let first = candidates.first else {
            throw TweakcnImport.ImportError.badURL(text)
        }
        // Built-ins answer at <name>.json, community themes at <id> — JSON
        // either way, whatever the extension: every address is tried, and
        // the first that parses as a registry file wins.
        var failure: Error = TweakcnImport.ImportError.notFound(first.absoluteString)
        for url in candidates {
            let data: Data
            do {
                let (body, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    failure = TweakcnImport.ImportError.notFound(url.absoluteString)
                    continue
                }
                data = body
            } catch {
                failure = error
                continue
            }
            do {
                let parsed = try TweakcnImport.parseRegistry(data)
                let name = TweakcnImport.displayName(parsed.name, url: url)
                return TweakcnImport.family(named: name, light: parsed.light, dark: parsed.dark)
            } catch {
                failure = error
            }
        }
        throw failure
    }

    // MARK: Global theme and appearance

    /// The chosen family's name — an old palette name stored by a previous
    /// Loom resolves to its family.
    public var globalFamilyName: String {
        let saved = UserDefaults.standard.string(forKey: Self.globalKey) ?? ThemeFamily.loom.name
        return family(named: saved)?.name ?? ThemeFamily.loom.name
    }

    /// Kept under its old name: every call site passes a family (or variant) name.
    public func setGlobalTheme(_ name: String) {
        UserDefaults.standard.set(family(named: name)?.name ?? name, forKey: Self.globalKey)
        onInputsChanged?()
        ensureFonts(ofFamilyNamed: globalFamilyName)
    }

    public func setAppearanceMode(_ mode: AppearanceMode) {
        appearanceMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.appearanceKey)
        apply(projectID: contextProjectID)
        onInputsChanged?()
    }

    /// Dark or light right now: what the mode says, or what macOS says.
    public var isDark: Bool { Self.resolveIsDark(mode: appearanceMode, systemIsDark: systemIsDark) }

    /// Pure: the one rule the appearance follows.
    nonisolated public static func resolveIsDark(mode: AppearanceMode, systemIsDark: Bool) -> Bool {
        switch mode {
        case .system: systemIsDark
        case .light: false
        case .dark: true
        }
    }

    static func currentSystemIsDark() -> Bool {
        NSApplication.shared.effectiveAppearance
            .bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func systemAppearanceChanged() {
        let dark = Self.currentSystemIsDark()
        guard dark != systemIsDark else { return }
        systemIsDark = dark
        apply(projectID: contextProjectID)
        onInputsChanged?()
    }

    // MARK: Per-project overrides (presentation preference → UserDefaults)

    public func projectThemeName(_ projectID: ProjectID) -> String? {
        overrides()[projectID.rawValue.uuidString].flatMap { family(named: $0)?.name }
    }

    public func setProjectTheme(_ name: String?, for projectID: ProjectID) {
        var map = overrides()
        map[projectID.rawValue.uuidString] = name.flatMap { family(named: $0)?.name }
        UserDefaults.standard.set(map, forKey: Self.projectsKey)
        onInputsChanged?()
    }

    private func overrides() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: Self.projectsKey) as? [String: String] ?? [:]
    }

    /// The effective palette for a context: the project's family, else the
    /// global one, in the variant the appearance calls for.
    public func apply(projectID: ProjectID?) {
        contextProjectID = projectID
        let next = palette(for: projectID)
        if next != palette { palette = next }
    }

    /// The palette a context resolves to, without making it the active one:
    /// the global theme, or a project's own colours on the global theme's
    /// shapes.
    public func palette(for projectID: ProjectID?) -> ThemePalette {
        let global = family(named: globalFamilyName) ?? .loom
        guard let name = projectID.flatMap(projectThemeName), name != global.name,
              let project = family(named: name) else { return global.palette(dark: isDark) }
        return Self.palette(of: project, shapedBy: global, dark: isDark)
    }

    /// A project's theme over the global one (ADR-0022): the project
    /// brings its colours, edges included — the repère « which project am I
    /// in » — and the radius, spacing, fonts, letter-spacing and shadow
    /// stay the global theme's. Going from a session of one project to a
    /// session of another recolours the window; it never re-lays it out,
    /// refits a terminal or takes the focus from a field.
    nonisolated public static func palette(of project: ThemeFamily, shapedBy global: ThemeFamily,
                                           dark: Bool) -> ThemePalette {
        var tokens = (dark ? project.dark : project.light).colorsOnly
        if !global.colorsOnly, var shape = (dark ? global.dark : global.light).design {
            shape.border = tokens.design?.border
            shape.input = tokens.design?.input
            tokens.design = shape
        }
        return ThemePalette(name: dark ? project.variantDarkName : project.variantLightName,
                            isLight: !dark, tokens: tokens)
    }
}

// MARK: - Built-in families

extension ThemeFamily {

    public static let builtins: [ThemeFamily] = [
        .loom, .dracula, .nord, .tokyoNight, .catppuccin,
        .one, .gruvbox, .monokai, .solarized,
    ]

    /// The Xirp-inspired default — the identity Loom shipped with — and its
    /// daylight counterpart.
    public static let loom = ThemeFamily(
        name: "Loom",
        light: ThemeTokens(
            background: "#F2F2F4", contentBackground: "#F7F7F9",
            surface: "#FFFFFF", surfaceRaised: "#ECECEF", cardBorder: "#DCDCE1",
            accent: "#D9782F", accentText: "#FFF7EF",
            primaryText: "#1C1C21", secondaryText: "#6B6B76", mutedText: "#9494A0",
            branch: "#1C9C95", danger: "#C9333C", groupHeader: "#2A9D63",
            stateWorking: "#2A9D63", stateNeedsInput: "#B8860B", stateIdle: "#3B6BB5"),
        // The charter's OLED dark: absolute black, zinc surfaces.
        dark: ThemeTokens(
            background: "#000000", contentBackground: "#000000",
            surface: "#09090B", surfaceRaised: "#121214", cardBorder: "#1D1D20",
            accent: "#E8945C", accentText: "#201204",
            primaryText: "#ECECEE", secondaryText: "#86868E", mutedText: "#6B6B73",
            branch: "#5CC8C2", danger: "#E5646C", groupHeader: "#4CC38A",
            stateWorking: "#4CC38A", stateNeedsInput: "#E5B455", stateIdle: "#6AA2E8"),
        lightName: "Loom Light", darkName: "Loom Dark", isBuiltIn: true)

    /// Dracula, and Alucard — its official light theme.
    public static let dracula = ThemeFamily(
        name: "Dracula",
        light: ThemeTokens(
            background: "#F7F3E3", contentBackground: "#FFFBEB",
            surface: "#FFFFFF", surfaceRaised: "#EFEBDB", cardBorder: "#DDD8C4",
            accent: "#644AC9", accentText: "#FFFFFF",
            primaryText: "#1F1F1F", secondaryText: "#6C664B", mutedText: "#9A9478",
            branch: "#036A96", danger: "#CB3A2A", groupHeader: "#14710A",
            stateWorking: "#14710A", stateNeedsInput: "#846E15", stateIdle: "#036A96"),
        dark: ThemeTokens(
            background: "#21222C", contentBackground: "#282A36",
            surface: "#2B2D3A", surfaceRaised: "#363948", cardBorder: "#44475A",
            accent: "#BD93F9", accentText: "#1E1029",
            primaryText: "#F8F8F2", secondaryText: "#9BA3C9", mutedText: "#6272A4",
            branch: "#8BE9FD", danger: "#FF5555", groupHeader: "#50FA7B",
            stateWorking: "#50FA7B", stateNeedsInput: "#F1FA8C", stateIdle: "#8BE9FD"),
        lightName: "Alucard", darkName: "Dracula", isBuiltIn: true)

    /// Nord: Polar Night, and Snow Storm as the light variant.
    public static let nord = ThemeFamily(
        name: "Nord",
        light: ThemeTokens(
            background: "#E5E9F0", contentBackground: "#ECEFF4",
            surface: "#F4F6FA", surfaceRaised: "#D8DEE9", cardBorder: "#C9D1DE",
            accent: "#5E81AC", accentText: "#ECEFF4",
            primaryText: "#2E3440", secondaryText: "#4C566A", mutedText: "#7B8394",
            branch: "#3B8A87", danger: "#BF616A", groupHeader: "#6A8F4E",
            stateWorking: "#6A8F4E", stateNeedsInput: "#B48A2E", stateIdle: "#5E81AC"),
        dark: ThemeTokens(
            background: "#2E3440", contentBackground: "#323846",
            surface: "#3B4252", surfaceRaised: "#434C5E", cardBorder: "#4C566A",
            accent: "#88C0D0", accentText: "#10222A",
            primaryText: "#ECEFF4", secondaryText: "#A3ABB8", mutedText: "#7B8394",
            branch: "#8FBCBB", danger: "#BF616A", groupHeader: "#A3BE8C",
            stateWorking: "#A3BE8C", stateNeedsInput: "#EBCB8B", stateIdle: "#81A1C1"),
        lightName: "Nord Light", darkName: "Nord", isBuiltIn: true)

    /// Tokyo Night, and Tokyo Night Day.
    public static let tokyoNight = ThemeFamily(
        name: "Tokyo Night",
        light: ThemeTokens(
            background: "#D6D8DF", contentBackground: "#E1E2E7",
            surface: "#E9E9EC", surfaceRaised: "#D0D5E3", cardBorder: "#B4B8C8",
            accent: "#2E7DE9", accentText: "#FFFFFF",
            primaryText: "#343B58", secondaryText: "#6172B0", mutedText: "#848CB5",
            branch: "#007197", danger: "#F52A65", groupHeader: "#587539",
            stateWorking: "#587539", stateNeedsInput: "#8C6C3E", stateIdle: "#2E7DE9"),
        dark: ThemeTokens(
            background: "#16161E", contentBackground: "#1A1B26",
            surface: "#1F2335", surfaceRaised: "#292E42", cardBorder: "#3B4261",
            accent: "#7AA2F7", accentText: "#0B1220",
            primaryText: "#C0CAF5", secondaryText: "#7982A9", mutedText: "#565F89",
            branch: "#7DCFFF", danger: "#F7768E", groupHeader: "#9ECE6A",
            stateWorking: "#9ECE6A", stateNeedsInput: "#E0AF68", stateIdle: "#7AA2F7"),
        lightName: "Tokyo Night Day", darkName: "Tokyo Night", isBuiltIn: true)

    /// Catppuccin Mocha, and Latte.
    public static let catppuccin = ThemeFamily(
        name: "Catppuccin",
        light: ThemeTokens(
            background: "#E6E9EF", contentBackground: "#EFF1F5",
            surface: "#F7F8FB", surfaceRaised: "#DCE0E8", cardBorder: "#CCD0DA",
            accent: "#8839EF", accentText: "#FFFFFF",
            primaryText: "#4C4F69", secondaryText: "#6C6F85", mutedText: "#9CA0B0",
            branch: "#179299", danger: "#D20F39", groupHeader: "#40A02B",
            stateWorking: "#40A02B", stateNeedsInput: "#DF8E1D", stateIdle: "#1E66F5"),
        dark: ThemeTokens(
            background: "#181825", contentBackground: "#1E1E2E",
            surface: "#24243A", surfaceRaised: "#313244", cardBorder: "#45475A",
            accent: "#CBA6F7", accentText: "#21102F",
            primaryText: "#CDD6F4", secondaryText: "#9399B2", mutedText: "#6C7086",
            branch: "#94E2D5", danger: "#F38BA8", groupHeader: "#A6E3A1",
            stateWorking: "#A6E3A1", stateNeedsInput: "#F9E2AF", stateIdle: "#89B4FA"),
        lightName: "Catppuccin Latte", darkName: "Catppuccin Mocha", isBuiltIn: true)

    /// One Dark, and One Light.
    public static let one = ThemeFamily(
        name: "One",
        light: ThemeTokens(
            background: "#EFEFF1", contentBackground: "#FAFAFA",
            surface: "#FFFFFF", surfaceRaised: "#E5E5E6", cardBorder: "#D4D4D8",
            accent: "#4078F2", accentText: "#FFFFFF",
            primaryText: "#383A42", secondaryText: "#696C77", mutedText: "#A0A1A7",
            branch: "#0184BC", danger: "#E45649", groupHeader: "#50A14F",
            stateWorking: "#50A14F", stateNeedsInput: "#C18401", stateIdle: "#4078F2"),
        dark: ThemeTokens(
            background: "#21252B", contentBackground: "#282C34",
            surface: "#2C313A", surfaceRaised: "#333842", cardBorder: "#3E4451",
            accent: "#61AFEF", accentText: "#0D1A26",
            primaryText: "#ABB2BF", secondaryText: "#828997", mutedText: "#5C6370",
            branch: "#56B6C2", danger: "#E06C75", groupHeader: "#98C379",
            stateWorking: "#98C379", stateNeedsInput: "#E5C07B", stateIdle: "#61AFEF"),
        lightName: "One Light", darkName: "One Dark", isBuiltIn: true)

    /// Gruvbox Dark, and Gruvbox Light.
    public static let gruvbox = ThemeFamily(
        name: "Gruvbox",
        light: ThemeTokens(
            background: "#F2E5BC", contentBackground: "#FBF1C7",
            surface: "#F9F5D7", surfaceRaised: "#EBDBB2", cardBorder: "#D5C4A1",
            accent: "#AF3A03", accentText: "#FBF1C7",
            primaryText: "#3C3836", secondaryText: "#665C54", mutedText: "#928374",
            branch: "#427B58", danger: "#9D0006", groupHeader: "#79740E",
            stateWorking: "#79740E", stateNeedsInput: "#B57614", stateIdle: "#076678"),
        dark: ThemeTokens(
            background: "#1D2021", contentBackground: "#232627",
            surface: "#282828", surfaceRaised: "#3C3836", cardBorder: "#504945",
            accent: "#FE8019", accentText: "#291302",
            primaryText: "#EBDBB2", secondaryText: "#A89984", mutedText: "#7C6F64",
            branch: "#8EC07C", danger: "#FB4934", groupHeader: "#B8BB26",
            stateWorking: "#B8BB26", stateNeedsInput: "#FABD2F", stateIdle: "#83A598"),
        lightName: "Gruvbox Light", darkName: "Gruvbox Dark", isBuiltIn: true)

    /// Monokai, and a sunlit variant in the spirit of Monokai Pro Light.
    public static let monokai = ThemeFamily(
        name: "Monokai",
        light: ThemeTokens(
            background: "#EFE6DD", contentBackground: "#F8EFE7",
            surface: "#FFF9F3", surfaceRaised: "#E6DDD4", cardBorder: "#D5CCC3",
            accent: "#218871", accentText: "#FFFFFF",
            primaryText: "#2C232E", secondaryText: "#6E6A70", mutedText: "#A59F9A",
            branch: "#2473B6", danger: "#CE4770", groupHeader: "#218871",
            stateWorking: "#218871", stateNeedsInput: "#B16803", stateIdle: "#2473B6"),
        dark: ThemeTokens(
            background: "#1E1F1C", contentBackground: "#232420",
            surface: "#272822", surfaceRaised: "#3E3D32", cardBorder: "#49483E",
            accent: "#A6E22E", accentText: "#141704",
            primaryText: "#F8F8F2", secondaryText: "#A59F85", mutedText: "#75715E",
            branch: "#66D9EF", danger: "#F92672", groupHeader: "#A6E22E",
            stateWorking: "#A6E22E", stateNeedsInput: "#E6DB74", stateIdle: "#66D9EF"),
        lightName: "Monokai Light", darkName: "Monokai", isBuiltIn: true)

    /// Solarized Dark and Solarized Light — the pair that started the idea.
    public static let solarized = ThemeFamily(
        name: "Solarized",
        light: ThemeTokens(
            background: "#FDF6E3", contentBackground: "#FBF2DC",
            surface: "#EEE8D5", surfaceRaised: "#E4DCC5", cardBorder: "#D3CBB7",
            accent: "#268BD2", accentText: "#FDF6E3",
            primaryText: "#073642", secondaryText: "#586E75", mutedText: "#93A1A1",
            branch: "#2AA198", danger: "#DC322F", groupHeader: "#859900",
            stateWorking: "#859900", stateNeedsInput: "#B58900", stateIdle: "#268BD2"),
        dark: ThemeTokens(
            background: "#002B36", contentBackground: "#03303C",
            surface: "#073642", surfaceRaised: "#0D4350", cardBorder: "#1A4A56",
            accent: "#268BD2", accentText: "#FDF6E3",
            primaryText: "#EEE8D5", secondaryText: "#93A1A1", mutedText: "#657B83",
            branch: "#2AA198", danger: "#DC322F", groupHeader: "#859900",
            stateWorking: "#859900", stateNeedsInput: "#B58900", stateIdle: "#268BD2"),
        lightName: "Solarized Light", darkName: "Solarized Dark", isBuiltIn: true)
}
