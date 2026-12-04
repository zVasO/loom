# Loom

Application macOS native qui orchestre des sessions d'agents de codage CLI : chaque session vit dans un terminal persistant sur son propre worktree Git, avec détection d'état en temps réel et historique complet.

## Language

### Cœur

**Projet** :
Un dossier local (généralement un repo Git) auquel se rattachent des sessions.
_Avoid_ : workspace (c'est la carte de l'onglet Sessions), repo (« repo » désigne le dépôt Git lui-même, pas le concept Loom)

**Session** :
L'unité centrale : un agent CLI exécuté dans un terminal persistant, attaché à un répertoire de travail, avec un cycle de vie et un transcript. C'est toujours la session *Loom* ; pour celle du CLI, dire « session native ».
_Avoid_ : tâche, task, conversation

**Session native** :
La session interne au CLI de l'agent (ex. l'ID que `claude --resume` accepte). Une Session Loom référence au plus une session native.
_Avoid_ : session agent, session Claude (ambigu avec Session)

**Agent** :
Le programme CLI hébergé par une session (Claude Code, Codex, Gemini CLI). Loom l'héberge, ne le remplace pas.
_Avoid_ : bot, modèle, IA

**Terminal principal** :
Le terminal d'une session qui héberge le process de l'agent.

**Terminal secondaire** :
Un shell libre supplémentaire ouvert dans le même worktree qu'une session.
_Avoid_ : onglet (terme UI, pas domaine)

**Workspace** :
La carte d'une session dans l'onglet Sessions : son nom, ses badges, sa branche en tête, puis une ligne par enfant — la session claude d'origine, les autres sessions claude ouvertes dans le même worktree, ses terminaux secondaires, ses navigateurs, le navigateur de l'agent, son onglet Git. L'en-tête porte, au survol, une icône par type d'enfant à ouvrir et la croix qui ferme tout le workspace ; un enfant ne porte que sa croix. L'en-tête tient en trois lignes : le nom, les badges et la branche, puis les actions (une icône par type d'enfant, la croix à droite). Une session claude d'un workspace peut le quitter : glissée sur une autre carte, ou par « Move to › Into Workspace », elle devient une ligne de cet autre workspace (elle garde son dossier et sa branche) ; glissée sur le titre d'une section ou de son projet, ou par « Move to › New Workspace », elle devient un workspace à elle, rangé là. Un workspace seul (sans autre session, terminal ni navigateur) peut aussi entrer dans un autre. API : `session.setWorkspace`, `loom session move`. Les workspaces se regroupent par dossier (projet) ou en une seule liste, et se trient à la main (glisser), par date de création ou par nom — CODE REVIEW suit le même choix.
_Avoid_ : pile, stack (anciens noms de la carte), projet (le projet est le dossier)

**Discussion** :
Un lien que l'utilisateur ouvre entre des sessions claude (clic droit sur une session › « Talk With… », ADR-0028) : une fenêtre liste toutes les sessions claude comme les cartes workspace (par projet, le nom, les badges et la branche du workspace, puis ses sessions) ; il en choisit une ou plusieurs et, s'il veut, un sujet. Loom présente les sessions les unes aux autres dans leur saisie, puis chacune écrit aux autres par l'outil `loom_talk_send` (`loom talk send`) ; Loom tape le message chez la destinataire une fois son tour fini, jamais par-dessus une demande de permission. Une discussion se met en pause après 20 messages ; « Talks › Resume » en redonne 20, « End Talk » la ferme. Une session ne peut écrire qu'aux sessions avec lesquelles l'utilisateur l'a liée.
_Avoid_ : chat (la vue conversation est autre chose), canal, conversation (une conversation est celle d'une session native)

**Section** :
Un bloc de l'onglet Sessions, sous les projets, où l'on range des workspaces : CODE REVIEW, celle de Loom (les sessions nées de l'onglet PR y vont d'elles-mêmes), et celles que l'utilisateur crée, renomme, réordonne et supprime. Un workspace y est rangé par le menu « Move to » de sa carte, en le glissant sur le titre d'une section (tri manuel), ou par l'API (`session.setSection`, `loom section set`) ; rangé à la main, il y reste, même une revue que CODE REVIEW prendrait. Supprimer une section ne ferme rien : ses workspaces retournent où les règles les mettent. Un rangement d'affichage, comme un badge.
_Avoid_ : bloc (« bloc » désigne déjà les blocs de workflow, ADR-0020), dossier, groupe (le groupe est celui d'un projet)

**Superviseur** :
Un claude que Loom lance en arrière-plan (`claude -p`, sans session visible) toutes les X minutes (Réglages › Sessions › Supervisor, ADR-0030) pour passer les sessions en revue : laquelle attend l'utilisateur, laquelle attend un tiers (la PO sur un ticket) et si la réponse est arrivée. Il propose aussi des noms et des sections ; ses propositions s'appliquent au clic, ou d'elles-mêmes en mode automatique. Il lit, ne poste ni ne committe.
_Avoid_ : agent de fond, daemon, watcher

**Worktree** :
Checkout Git isolé créé pour une session, sur sa propre branche. Détruit ou conservé indépendamment de la session.

**Navigateur de l'agent** :
Le navigateur propre à une session, que son agent pilote par les outils `browser_*` (ADR-0014) : distinct des navigateurs « Web n » de l'utilisateur, il s'affiche dans le panneau latéral. Il exécute des scripts dans ses pages — le seul de Loom à le faire. Il tourne sur l'un de deux **moteurs**, fixé au lancement de la session (ADR-0016) : Chromium sans fenêtre, piloté par le protocole DevTools, ou WebKit.
_Avoid_ : navigateur de test, bot, navigateur headless

**Moteur du navigateur de l'agent** :
Ce qui fait tourner les pages du navigateur de l'agent : Chromium (`chrome-headless-shell` téléchargé par Loom sur un clic, celui de Playwright, ou un navigateur Chromium choisi dans les Réglages) ou WebKit, le repli. Réglage Automatique (par défaut), Chromium ou WebKit ; une session garde le sien jusqu'à sa reprise. Les navigateurs « Web n » de l'utilisateur restent WebKit.
_Avoid_ : navigateur (pour le moteur), backend, driver

**Profil web de l'agent** :
Le stockage (cookies, localStorage, IndexedDB) des navigateurs d'agent d'un même projet, persistant d'une session à l'autre ; privé et oublié pour une session sans projet ou une revue. Jamais celui de l'utilisateur. Supprimé avec son projet. Chaque moteur a le sien : un login fait sous WebKit n'existe pas sous Chromium.
_Avoid_ : profil (seul — WEB-02 réserve « profils » à ceux de l'utilisateur), session web, cookies

**Mode sites locaux** :
Le réglage qui borne les navigateurs d'agent aux adresses de la machine (localhost, 127.0.0.1) et aux hôtes listés : chaque chargement http(s) et ws(s) — page, script, requête, socket — filtré par WebKit, ou envoyé par Chromium à un proxy de Loom qui refuse tout le reste ; WebRTC et la résolution DNS anticipée coupés. Désactivé par défaut. Il ne borne que les pages, pas les autres outils de l'agent.
_Avoid_ : pare-feu, sandbox, mode hors ligne

**Instantané de page** :
L'arbre d'accessibilité d'une page en texte (YAML), avec une **référence** (`e12`) par élément visible : ce que l'agent lit pour agir. Une référence ne vaut que pour le dernier instantané.
_Avoid_ : snapshot (c'est celui du terminal, ADR-0008), capture (une capture est une image), DOM

**Panneau latéral** :
Le navigateur affiché à droite du terminal d'une pile, dans l'onglet Sessions : un des navigateurs de la pile ou le navigateur de l'agent, choisi dans son en-tête ; l'agent l'ouvre sur le sien la première fois qu'il s'en sert. Il appartient à la pile, pas à l'onglet — un terminal secondaire montre le même. L'ouvrir, le fermer ou finir de le redimensionner coûte un redimensionnement du terminal, jamais plus.
_Avoid_ : split view, tiroir (le tiroir est celui de l'onglet PR)

**Transcript** :
L'enregistrement intégral et continu de la sortie d'un terminal, conservé après la fin de la session.
_Avoid_ : log, historique (« historique » = la liste des sessions passées)

**Vue conversation** :
La seconde façon de voir une session dans l'onglet Sessions (ADR-0023) : la conversation de sa session native en messages — Markdown rendu, appels d'outils repliés, champ de réponse —, lue dans le fichier `.jsonl` que l'agent tient lui-même. L'autre est son terminal, où l'agent tourne et où l'on répond à ses demandes de permission ; « Terminal | Chat » passe de l'une à l'autre. Ce qu'on y écrit est tapé dans le terminal.
_Avoid_ : transcript (c'est l'enregistrement d'un terminal), historique (la liste des sessions passées)

**Action de fin de session** :
Un prompt, réglé une fois pour toutes dans Réglages › Sessions, que Loom donne à un claude en arrière-plan chaque fois qu'une session se termine (ADR-0029) : claude reprend une copie de la conversation de la session native, sans rien y ajouter, et ne touche qu'aux fichiers du dossier de la session et de celui de l'action (un vault Obsidian, un journal). Deux préréglages : la note Obsidian du ticket, le journal des points bloquants. À ne pas confondre avec la suite mise en file par le bouton ↳ d'une session, qui lance une nouvelle session visible.
_Avoid_ : hook (les hooks sont ceux de Claude Code, ADR-0005), post-session, tâche de fin

**Reprise** :
Relance d'une session `interrupted` via le mécanisme natif de l'agent (ex. `claude --resume <session native>`).
_Avoid_ : restauration (les PTY ne survivent pas ; on reprend la conversation, pas le process)

**Fenêtre de contexte** :
La taille d'entrée maximale du modèle qui sert une session (200k ou 1M tokens selon le modèle), lue dans les enregistrements natifs de l'agent. C'est la référence du pourcentage affiché par l'anneau de l'en-tête de session.
_Avoid_ : quota, limite (la limite d'usage est autre chose)

**Badge** :
Étiquette courte et colorée portée par une session (`PR #42`, `review`, `wip`). Une session en porte zéro ou plusieurs, dans l'ordre d'attribution ; les définitions (nom + couleur) sont globales à l'app. Une métadonnée, jamais un état.
_Avoid_ : label, tag

### Onglet PRs

**Mode Browse** :
Le mode de l'onglet PRs où l'on trouve les pull requests : un rail de portées à gauche (en attente de moi, tous les projets, un projet, une recherche GitHub, les dépôts à ajouter) et un tableau triable. On n'y relit rien : une PR choisie part en Review.
_Avoid_ : liste, sidebar, barre latérale (il n'y a plus de liste à côté du diff)

**Mode Review** :
Le mode de l'onglet PRs où l'on relit : un onglet par PR ouverte, l'espace de travail (aperçu, fichiers, diff), la session de review dans le **tiroir**. Les deux modes ne partagent jamais l'écran ; ⌘1 / ⌘2 basculent.
_Avoid_ : détail, vue PR

**Portée** :
Ce que le tableau de Browse liste, choisie dans son rail. Les portées de projets passent par le filtre de PR ; « en attente de moi » et la recherche sont des requêtes GitHub à part.
_Avoid_ : scope (terme du code), dossier

**Stack de PR** :
Des pull requests empilées d'un même projet : une PR dont la branche de base est la branche d'une autre PR ouverte est posée dessus. Le stack se lit du bas (la PR qui vise la branche par défaut) vers le haut. GitHub les numérote lui-même (stacked PRs, page `github.com/o/r/stack/42`, API `repos/{o}/{r}/stacks/{n}`) : coller l'URL d'un stack dans le champ de l'onglet Quêtes prépare les quêtes de toutes ses PR (deux sessions à la fois, les autres en file) ; dans la recherche de Browse ou « Review code », elle lance leurs revues. Sans URL, Loom devine le stack d'une PR d'après les branches des listes déjà chargées, et le clic droit sur une PR d'un stack propose les mêmes actions.
_Avoid_ : pile (ancien nom de la carte workspace), chaîne

**Actions d'une PR** :
Le même menu au clic droit partout où une PR apparaît (tableau Browse, onglet de PR, liste d'un projet, tableau des quêtes) : préparer ou ouvrir sa quête, lancer ou rouvrir sa revue, l'ouvrir en Review, les actions de son stack, l'ouvrir sur GitHub, copier le lien. Une quête se lance aussi depuis l'URL d'une PR ou d'un stack, collée dans le champ de l'onglet Quêtes ou par « Start a quest » dans la palette. L'onglet Quêtes ne liste pas les PR à relire et n'interroge pas GitHub pour elles : le relecteur vient avec son lien.

### États de session

**working** :
L'agent produit activement (génération, exécution d'outils).

**needs_input** :
L'agent est bloqué en attente d'une action de l'utilisateur : question posée, demande de permission. C'est l'état qui déclenche badge et notification.
_Avoid_ : waiting, blocked

**idle** :
L'agent a terminé son tour sans rien demander ; le process vit toujours et accepte un nouveau prompt.
Frontière `idle`/`needs_input` : un agent qui termine son tour par une question est `needs_input`, pas `idle`. Validé pour Claude Code : hooks `PermissionRequest`/`Notification` pour les blocages certains, classification du `last_assistant_message` de `Stop` pour les questions de fin de tour (voir docs/research/claude-code-hooks.md §4).

**completed / failed** :
Le process de l'agent s'est terminé (exit 0 / exit ≠ 0). États terminaux du process, pas de la session (une session `completed` reste consultable).

**interrupted** :
La session était vivante quand l'app s'est arrêtée ; candidate à la Reprise.

**archived** :
La session est sortie des vues actives par l'utilisateur ; transcript et métadonnées restent consultables.
_Avoid_ : supprimée (l'archivage ne détruit rien)

### Détection d'état

**Hook** :
Signal émis par l'agent lui-même (mécanisme de hooks de son CLI) vers l'app. Source d'état prioritaire.

**Heuristique** :
Inférence d'état par observation externe (silence du flux, motifs de prompt, CPU). Source de repli, jamais prioritaire sur un hook récent.

**Source** :
L'origine d'une transition d'état : hook, heuristique, process (exit), ou utilisateur. Toute transition est journalisée avec sa source.

### Personnalisation

**Skill** :
Dossier d'instructions réutilisable par un agent (ex. `SKILL.md`), à portée globale ou projet. Loom les affiche et les gère, ne les exécute jamais.

**Rule** :
Fichier d'instructions injecté en contexte par l'agent (ex. `CLAUDE.md`), à portée globale ou projet.
_Avoid_ : mémoire, config

**Shadowing** :
Situation où un skill projet porte le même nom qu'un skill global et le remplace pour ce projet.

**Thème** :
Ensemble de couleurs couvrant deux espaces : UI et Terminal. Résolu en cascade : thème global → override projet → hérité par les sessions.

**Design (d'un thème)** :
Ce qu'un thème dit au-delà de ses couleurs : rayon, espacement, polices, interlettrage, bords et ombre. Seul un thème qui l'apporte en a un (un import tweakcn, ADR-0022) ; sans lui, c'est la charte qui s'applique. Les vues lui passent la valeur de la charte et reçoivent la sienne.
_Avoid_ : style (le « style de document » est celui des rapports), skin, look

**Tournée des thèmes** :
L'app réelle promenée sous chaque thème d'un plan, une image par écran (`LOOM_AUTOTEST=themes`, `Tests/ThemeTour`) — le contrôle à l'écran de ce qu'un thème importé fait à l'affichage.
_Avoid_ : snapshot tests (rien n'est comparé à une image de référence), captures

**Override projet** :
Choix d'un projet de dévier du thème global — soit thème complet, soit accent seul.

**Accent** :
La couleur signature d'un projet, portée par ses cartes de session ; le repère visuel « je suis dans quel projet ? ».

### Extensions

**Extension** :
Une page web tierce (HTML/JS/CSS) que Loom affiche dans l'onglet Extensions, isolée dans sa propre vue web, et qui ne parle à Loom que par le pont. Installée (copiée) ou liée (servie depuis son dossier, pour le développement).
_Avoid_ : plugin, add-on, intégration

**Outil d'extension** :
Une action qu'une extension déclare dans son manifeste (`contributes.tools`) et que les agents appellent par la CLI (`loom extension call`) ou le MCP de Loom (`loom_extension_call`) ; Loom la passe à la page, qui répond (ADR-0031). Demande la permission `agents`.
_Avoid_ : commande (celle de ⌘K, pour l'utilisateur), outil MCP (le générique de Loom qui les porte)

**Manifeste** :
Le fichier `loom-extension.json` d'une extension : son identité, sa page d'entrée, la version du pont visée, ses permissions, ses commandes.

**Pont** :
`window.loom` : l'API qu'une extension appelle, et les événements qu'elle reçoit. Chaque appel est vérifié côté Loom.
_Avoid_ : SDK (le SDK n'est que l'enveloppe JavaScript du pont)

**Permission** :
Ce qu'une extension demande dans son manifeste au-delà de sa propre page : des hôtes réseau, la lecture ou le lancement de sessions, la lecture des projets.

**Autorisation** :
Les permissions que l'utilisateur a accordées. Une extension tourne avec ce que son manifeste demande *et* que l'autorisation couvre ; un manifeste qui demande plus attend une nouvelle autorisation.
_Avoid_ : grant, consentement (le consentement est le geste, l'autorisation son résultat)

**Hôte accordé** :
Un hôte réseau qu'une extension a demandé à l'usage (`optionalNetwork`, ADR-0015) — le site d'un flux que l'utilisateur vient d'ajouter — et que l'utilisateur a approuvé dans une feuille de Loom. Gardé à côté de l'autorisation, jamais dedans ; retiré dans les réglages.
_Avoid_ : permission dynamique, hôte optionnel

### Workflows

**Workflow** :
Un graphe nommé d'étapes, dessiné dans l'onglet Workflows (ADR-0017) ou parti d'un gabarit (ADR-0021) : un départ, des étapes, des chemins entre elles. Plusieurs chemins sortants s'exécutent en parallèle ; plusieurs entrants attendent tous. Ses runs lisent le projet, ou travaillent sur leur propre branche.
_Avoid_ : pipeline, automation, flow (seul)

**Étape** (nœud) :
Une case du graphe : départ, contexte (la PR, le ticket, le repo), agent, condition, boucle, artefact. Nommée par un identifiant court (`php`) que les gabarits citent.
_Avoid_ : task, job

**Expert** :
Un agent d'un seul domaine (PHP, sécurité…), réutilisé d'un workflow à l'autre : ses instructions, son modèle, ses skills, ses connecteurs, les outils qu'il peut utiliser.
_Avoid_ : persona, bot, sous-agent

**Connecteur** :
Une source de données ou d'outils pour les étapes : un serveur MCP que Loom démarre, joint en HTTP, ou déjà configuré dans Claude Code. Ses secrets sont au Trousseau.
_Avoid_ : intégration, plugin

**Run** :
Une exécution d'un workflow, sur ses entrées (projet, PR, clé Jira), conservée avec l'état de chaque étape, ses réponses et son coût.
_Avoid_ : exécution (dans le code), job

**Passe** :
Un tour du corps d'une boucle ; « 3 passes » = la première et deux relances.

**Bloc** :
Une case de la palette faite par l'utilisateur (ADR-0019) : un agent avec son prompt, ses champs, son verdict, ses règles. Les cases posées depuis lui le suivent ; chacune ajoute ses consignes et règles propres.
_Avoid_ : template, modèle de case

**Règle** :
Une phrase que l'étape doit suivre, posée sur un bloc, une case, un lien ou une reprise, ou rangée dans un jeu de règles ; ajoutée au prompt système, avec sa provenance.
_Avoid_ : contrainte, policy

**Verdict** :
La réponse courte d'une étape parmi des options, la meilleure d'abord (`ok`, `à revoir`) ; les liens la suivent.

**Reprise** :
Un lien qui remonte : sur un verdict, les étapes de sa cible jusqu'à sa source repassent, quelques fois au plus.
_Avoid_ : boucle (c'est la case Loop), retry (dans l'UI)

**Proposition** :
Ce qu'un agent a créé ou modifié par l'API (ADR-0020) : un workflow, un bloc, un jeu de règles, un expert, une review planifiée. Inerte jusqu'à ce que la personne la valide ; entre-temps, la version validée avant fait foi.
_Avoid_ : brouillon, draft

**Orchestrateur** :
La session visible qui pilote un run (ADR-0018) : elle reçoit le résultat de chaque étape, leur pose des questions, en relance, en saute, arrête le run. Une par run, rangée sous Sessions › Workflows.
_Avoid_ : agent chef, superviseur, manager

**Intervention** :
Ce que l'orchestrateur fait à une étape, et qui entame son budget : une question, une relance, un saut.
_Avoid_ : commande, action (seul)

**Artefact** :
Le rapport HTML qu'un run écrit, dans un thème de Loom.
_Avoid_ : export, document (seul)

**Gabarit** :
Un workflow prêt à lancer que Loom propose dans la galerie de l'onglet Workflows (ADR-0021) : copié dans la bibliothèque, avec ses experts, quand on le lance ou qu'on l'ouvre. La bibliothèque, elle, démarre vide.
_Avoid_ : modèle (c'est celui de claude), template (dans l'UI seulement), workflow par défaut

**Tâche** (d'un run) :
Ce qu'un run doit faire, dans les mots de la personne, saisi au lancement et cité par `{{run.task}}`. Elle nomme le run et sa branche.
_Avoid_ : prompt (c'est celui d'une étape), note (la note accompagne, la tâche commande)

**Branche du run** :
Le worktree et la branche `loom/…` qu'un run crée pour lui quand son workflow travaille « sur sa propre branche » : ses étapes y écrivent, le dossier du projet ne bouge pas, et c'est ce que le run laisse.
_Avoid_ : sandbox, espace de travail (dans l'UI : « where its runs work »)

**Poursuivre** (une conversation) :
Pour une étape, reprendre la conversation d'une étape d'avant — ou la sienne à la passe suivante — au lieu de démarrer un nouvel agent : la même session pour une étape visible, `claude -p --resume` pour une étape headless.
_Avoid_ : reprise (c'est le lien qui remonte, ou celle d'une session interrompue), mémoire

