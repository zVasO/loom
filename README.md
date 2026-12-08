# Loom

Environnement de développement agentique natif macOS : chaque session d'agent CLI
(Claude Code en tête) vit dans un terminal persistant sur son propre worktree Git,
avec détection d'état en temps réel, transcripts continus et historique complet.

Le cahier des charges fait foi : [`cahier-des-charges-loom.md`](cahier-des-charges-loom.md).
Le vocabulaire canonique vit dans [`CONTEXT.md`](CONTEXT.md), les décisions dans
[`docs/adr/`](docs/adr/), les recherches en sources primaires dans [`docs/research/`](docs/research/).

## Démarrer

```sh
swift build -c release          # construit l'app ET loom-hook (détection d'état)
swift run -c release LoomApp    # IMPORTANT : release — le debug est 10-50× plus lent
                                # sur le rendu terminal (parse par cellule non optimisé)
```

Tests : `swift test` (process réels, repos Git réels, sockets réels).
SDK des extensions et exemple Jira : `cd Examples/extensions && npm test`.
Scripts du navigateur de l'agent : `node --test Tests/AgentBrowserJS/*.test.mjs`
(sur un vrai DOM si Playwright est installé) ; son moteur Chromium sur un vrai
Chromium, par le protocole DevTools : `node --test --test-concurrency=1 Tests/AgentBrowserCDP/*.test.mjs`
(et `LOOM_CHROMIUM=<chrome-headless-shell> swift test` pour les tests Swift de bout en bout) ;
l'app entière : `LOOM_AUTOTEST=agent-browser LOOM_AUTOTEST_ENGINE=chromium|webkit swift run LoomApp`
(rapport et latences p50/p90 dans `/tmp/loom-agent-browser-report.json`).
Affichage sous les thèmes : `LOOM_AUTOTEST=themes` promène l'app sous chaque thème d'un plan
— les intégrés, et les exports tweakcn de `Tests/ThemeTour/themes` suivis en entier ou pour
leurs couleurs — et enregistre une image par écran (`Tests/ThemeTour/README.md`) ; en CI,
le job « theme tour » (lancé à la main, entrée `themes`) rend les images en artefact.

Release signée/notariée : `./scripts/release-wizard.sh` (guide interactif, 6 étapes) la première fois ;
ensuite `./scripts/build-release.sh` en local, ou un tag `v*` poussé, et le workflow
`Release` publie le DMG (double-clic, glisser dans Applications) en release GitHub.

## Ce que la v1 sait faire

- **Sessions** : lancement depuis un objectif (UC-1), worktree isolé `loom/<slug>`
  par session, arrêt escaladé SIGINT→SIGTERM→SIGKILL, Reprise après crash sous le
  même identifiant (`claude --resume`, UUID imposé au lancement), archivage,
  historique, recherche FTS5, palette ⌘K. Dans la barre latérale, une carte de session
  se réduit à son titre à l'unité (chevron au survol, ou menu contextuel), et le
  reste d'un lancement à l'autre ; le bouton de la liste les réduit toutes.
- **Détection d'état — le différenciateur** : deux canaux fusionnés par une machine
  à états pure (fenêtre de priorité hooks 10 s, hystérésis 2 s, péremption 4 s).
  Canal hooks : `--settings` injecté par session → binaire `loom-hook` → socket
  Unix 0600 → token par session → réducteur. Canal heuristique (agents sans hooks) :
  silence/octets/motifs d'invite/CPU. `needs_input` badge la carte et notifie.
- **Terminal** : SwiftTerm headless confiné à une queue sérielle par session
  (sa doc ment sur la thread-safety — voir ADR-0007), `TerminalSurface` `@Observable`
  dont l'écran n'est jamais vide, transcripts bruts + dé-ANSI-isés en continu,
  rotation 10 Mo.
- **Vue conversation** (ADR-0023) : dans l'onglet Sessions, le sélecteur
  « Terminal | Chat » de l'en-tête (⌘⇧M) montre la même session comme une
  conversation — réponses de claude en Markdown (titres, listes imbriquées,
  tableaux, blocs de code), appels d'outils repliés sur une ligne avec leur
  résultat, champ de message en bas (Retour envoie, ⇧Retour va à la ligne). Elle
  est lue dans le fichier de la session native (`~/.claude/projects/…/<uuid>.jsonl`),
  jamais dans l'écran, et suit un `/resume` ou un `/clear`. Ce qu'on y écrit est
  tapé dans le terminal de la session, où claude continue de tourner. Une demande
  de permission (ou une question à options) que claude dessine dans son terminal
  s'affiche dans le chat en carte, un bouton par option, que la session se dise au
  travail ou non (ADR-0025). Un sous-agent lancé par claude a sa carte : ce qu'on lui
  a demandé, s'il travaille encore, combien d'outils et de temps ; ouverte, elle
  montre sa propre conversation (ses appels d'outils, ce qu'il dit), suivie pendant
  qu'il travaille. Pendant que
  claude travaille, Stop l'interrompt (Échap) et l'éclair envoie le message tout de
  suite au lieu de le mettre en file. Un message envoyé s'affiche aussitôt, en
  attendant que claude l'écrive ; la conversation suit le fichier dès qu'il change.
  Une image collée (⌘V) ou déposée sur le chat attend en vignette au-dessus du champ ;
  envoyée, elle part comme un chemin collé dans claude (qui en fait une pièce jointe,
  `[Image #1]`) et s'affiche dans le message, relue dans le fichier de claude.
- **Activité** : ce que les sessions utilisent le plus — serveurs MCP (et leurs outils),
  skills, sous-agents, hooks, commandes slash, outils — classé par nombre d'appels, avec
  les erreurs et ce qui est proposé sans jamais être appelé. Les barres de l'en-tête d'une
  session l'ouvrent pour cette session (ses sous-agents compris) ; celles de la barre du
  haut, pour toutes les sessions claude de la machine sur 7, 30 ou 90 jours. Tout est lu
  dans les fichiers de claude (`ClaudeActivity`), rien ne sort de la machine. Un hook n'est
  compté que si claude en a écrit une ligne.
- **Thèmes livrés** : les classiques (Loom, Dracula, Nord…) et quinze thèmes à design propre
  (`ThemeGallery.swift` : polices, rayon, espacement, bords, ombres) — dix audacieux (Neon City,
  Brutal, Vaporwave, Phosphor, Blaze, Bauhaus, Outrun, Candy, Blueprint, Velvet) et cinq pour les
  longues sessions (Paper, Dusk, Sage, E-Ink, Night Shift).
- **Onglet Git d'une session** : le bouton Git ouvre un onglet dans la pile de la session (un seul
  par session, comme le navigateur de l'agent), en pleine largeur — à gauche Changes (les fichiers)
  ou History (les commits de la branche), à droite le diff en couleurs du fichier ou du commit
  choisi ; commit / push / review / PR sur une seule ligne en haut. Le diff a toute la place :
  le panneau de la flotte ne s'affiche pas sous cet onglet, un commit choisi remplace la liste
  des commits par celle de ses fichiers (une seule colonne), et un bouton replie cette colonne.
- **Journal Obsidian** (`Integrations/obsidian-loom-daily`) : un plugin Obsidian qui, toutes les
  30 minutes, résume en une puce par session ce que les sessions claude ont fait, sous `## Loom` dans
  la note du jour ; réglé dans Obsidian.
- **Git** : worktrees avec collisions départagées, status porcelain v2, diff
  (non-suivis compris), suppression refusée si travail non commité.
- **Pull requests** : onglet PR sur le `gh` de l'utilisateur — projets locaux,
  orgs du compte (repos ajoutés comme projets en un clic, clone via gh), inbox
  « en attente de moi » tous repos confondus, recherche locale + GitHub, ouverture
  par URL, diff côte à côte, checks CI détaillés, commentaires de ligne mis en
  brouillon et envoyés en une seule review avec le verdict, session claude par PR,
  un onglet par PR ouverte (aperçu réutilisé au clic, épinglé par la review),
  conservés d'un onglet de l'app à l'autre et d'un lancement à l'autre.
- **Palette ⌘K** (ADR-0024) : un calque de la fenêtre, pas une feuille — ni fenêtre
  à construire ni transition, la liste suit la frappe en une passe. Une action peut y
  poser sa question : « Review code » demande l'URL d'une pull request (reprise du
  presse-papiers quand il en contient une) ou `owner/repo#12`, et Retour lance sa
  review dans l'onglet PRs. ⌘⇧R (lettre réglable dans Réglages › Raccourcis, aussi
  dans le menu File) ouvre la palette directement sur cette question.
- **Reviews planifiées** : des plannings (heure, jours) sur des tranches de PR —
  un projet + une requête GitHub (« needs review », un filtre perso…) + un maximum
  par passage. À l'heure dite (ou au réveil du Mac, jusqu'à 4 h de retard), Loom
  ouvre un onglet épinglé par PR sans voler l'écran, lance sa session de review
  (`/setup-pr-review` puis une review complète, quelques-unes à la fois) et importe
  le rapport que claude écrit dans `.loom-review/auto-review.json` : résumé dans la
  barre de verdict, commentaires sur les lignes du diff en commentaires en attente,
  verdict suggéré. L'humain relit, corrige, envoie. Une PR n'est revue à nouveau
  qu'après un push. Réglages › Scheduled reviews ; suivi dans le rail du mode Browse de l'onglet PRs.
- **Workflows** (ADR-0017, ADR-0021) : une tâche en entrée, une branche relue en
  sortie. L'onglet s'ouvre sur des **gabarits** prêts à lancer — Réaliser une tâche
  (plan, ton accord, implémentation, relecture indépendante qui renvoie le travail),
  Corriger jusqu'au vert, Relire une PR, Enquêter sur un bug. Un run peut travailler
  **sur sa propre branche** (un worktree à lui : ton dossier ne bouge pas, rien n'est
  poussé) ; une étape peut **poursuivre la conversation** d'une autre (le même
  développeur planifie, implémente et corrige) ; un run se lit comme une liste
  d'étapes avec leurs verdicts et leurs réponses. Dessous, des graphes d'étapes
  (éditeur React Flow embarqué) — départ, contexte (PR, ticket Jira via un connecteur
  Atlassian, repo), agents confiés à des **experts** (instructions, modèle, skills,
  connecteurs MCP, outils autorisés), conditions, boucles bornées, rapport final.
  Étapes en parallèle, réponses JSON validées entre étapes, headless (`claude -p`)
  ou en session visible ; estimation de coût avant lancement ; runs suivis en direct
  et conservés. Lancés à la main, depuis l'onglet d'une PR ou par une review
  planifiée. La bibliothèque démarre vide : un gabarit n'y entre que lorsqu'on le
  lance. Le rapport, animé, porte un thème
  de Loom (thème d’exemple Acme prêt dans `docs/themes/`). Un run peut avoir un
  **orchestrateur** (ADR-0018) : une session visible, sous Sessions › Workflows, qui
  reçoit chaque résultat, questionne une étape (même headless, en reprenant sa
  conversation), la relance avec des consignes, la saute ou arrête le run, dans un
  budget. Des **blocs** à soi dans la palette (liés : les modifier met à jour leurs
  utilisations), des **règles** sur un bloc, une case ou un lien, des **verdicts** que
  les liens suivent (« si ok », « sinon », reprise bornée « ↺ à revoir ≤2× »), une
  validation humaine, un « pour chaque » et des commandes (tests, lint) — ADR-0019.
  Un agent peut construire avec toi : « ✦ Create with AI » ouvre un Workflow builder,
  et toute session a les outils `loom_library_*` (workflows, blocs, règles, experts,
  reviews planifiées) — ce qu'elle enregistre est une **proposition** que tu valides
  (Workflows › To review) avant que ça tourne — ADR-0020.
  Guide : [`docs/workflows.md`](docs/workflows.md).
- **Instructions de session** : un texte ajouté au prompt système de chaque session
  claude (`--append-system-prompt`, lancement et reprise), éditable dans les
  Réglages — par défaut, tenir le titre et les badges de la session Loom à jour
  via les outils MCP `loom_*`.
- **Navigateur** : WKWebView à data store persistant (cookies GitHub conservés),
  UA Safari, LRU d'onglets, historique avec suggestions. Panneau latéral (⌘⇧B) :
  un navigateur de la pile à côté du terminal de la session, sans jamais
  réduire le terminal sous 80 colonnes de lui-même ni le redimensionner pendant
  un glisser.
- **Navigateur de l'agent** (ADR-0014, ADR-0016) : chaque session claude a son propre
  navigateur, à côté de son terminal, sur un profil isolé par projet (jamais les
  cookies de l'utilisateur ; privé pour les revues) — Chromium sans fenêtre quand
  Loom en trouve un (événements de confiance, pages qui tournent panneau caché,
  panneau interactif), WebKit sinon —, piloté par les outils MCP
  `browser_*` au format de Playwright MCP — naviguer, instantané d'accessibilité à
  références, cliquer, taper, remplir un formulaire, envoyer un fichier, touches,
  attendre, console, requêtes, capture (pleine page comprise), largeur de page,
  JavaScript, dialogues, onglets, scripts Playwright (`browser_run_code`, Chromium) —
  et par `loom browser <outil>`. L'agent ouvre le
  panneau sur son navigateur la première fois qu'il s'en sert. Outils
  pré-autorisés par défaut, coupables dans les Réglages. Guide :
  [`docs/agent-browser.md`](docs/agent-browser.md).
- **Persistance** : GRDB, migrations versionnées (v1→v4), journal des transitions
  avec source, marquage `interrupted` au relancement.
- **Extensions** (ADR-0011) : pages web tierces dans un onglet « Extensions »,
  chacune dans sa vue web isolée (store non persistant, CSP stricte, réseau
  bloqué sauf `loom.http.fetch` vers les hôtes consentis), pont `window.loom`
  gardé par les permissions du manifeste (lecture des sessions et projets,
  lancement toujours confirmé par une feuille native), secrets au Trousseau,
  commandes dans ⌘K ; extensions d'arrière-plan, alarmes natives, statut dans
  la barre du haut et écran de premier plan (ADR-0012). Exemples : un board Jira
  qui démarre une session depuis un ticket (`Examples/extensions/jira-board/`),
  un Pomodoro qui couvre Loom pendant les pauses (`Examples/extensions/pomodoro/`),
  une veille techno dont Claude résume les nouveautés chaque matin pour votre
  profil, et les tendances chaque semaine (`Examples/extensions/tech-watch/`,
  ADR-0015 : `claude -p` sans outils et hôtes accordés à l'usage). Les outils
  qu'une extension déclare répondent aux agents par `loom extension call` et
  le MCP (ADR-0031).
  Guide : [`docs/extensions.md`](docs/extensions.md).
- **Thèmes** : 9 familles intégrées, chacune en clair et en sombre ; apparence
  Système / Clair / Sombre (suivi de macOS en direct) ; override par projet ;
  import d'un thème tweakcn/shadcn (nom, URL ou CSS collé), toujours en entier :
  couleurs, bordures, rayon, espacement, polices (téléchargées depuis Google
  Fonts si le Mac ne les a pas), interlettrage et ombres ; dans Réglages › Thèmes,
  à côté de Clair/Sombre, on choisit de le suivre à la lettre ou pour ses couleurs
  seulement (ADR-0022) ; aperçu sur des
  composants factices avec bascule clair/sombre ; sémantique des badges invariante ;
  en option, le thème appliqué à Claude Code lui-même, en direct (ADR-0013).

## Architecture

Packages SPM aux frontières imposées (§6.1 du cahier des charges, ADR-0009) :
`LoomCore` (états, réducteur) ← `LoomTerminal` (PTY, moteur, runtime) ·
`LoomAgents` (adapter Claude Code, classification) · `LoomGit` · `LoomWeb` ·
`LoomPersistence` (GRDB, transcripts) · `LoomAPI` (contrat de l'API agents) ·
`LoomExtensions` (manifeste, permissions et pont des extensions, ADR-0011) ·
`LoomIPC` (socket hooks + requêtes) ←
`LoomSessions` (SessionManager, orchestration) ← `LoomApp` (SwiftUI).
Exécutables compagnons : `loom-hook` (hooks) et `loom` (CLI + serveur MCP de
l'API agents, ADR-0010 ; sa logique vit dans `LoomCLI`). Dans une session,
`loom docs` imprime la référence de l'API ; `loom mcp` la sert en outils MCP,
branché par `--mcp-config` au lancement. Le navigateur de l'agent vit dans
`LoomWeb/AgentBrowser` (ADR-0014) ; son moteur Chromium dans `LoomChromium`
(transport, processus, profils, attente) et `LoomWeb/AgentBrowser/Chromium` (ADR-0016).

Aucun service ne dépend de l'UI ; l'UI ne voit que des valeurs (`TerminalScreen`),
jamais le moteur. Tout accès moteur est confiné à la queue sérielle de sa session.

## Reste pour une release publique

Étapes humaines : dérouler `scripts/release-wizard.sh` (certificat Developer ID,
notarisation). Techniques : validation visuelle de l'app avec de vraies sessions
Claude Code, banc de rendu 120 Hz (risque assumé de l'ADR-0008), Sparkle,
terminaux secondaires (SES-04), Skills/Rules (SKL, P1), import de thèmes
iTerm/Ghostty (THM-05), tests d'endurance NFR-M.
