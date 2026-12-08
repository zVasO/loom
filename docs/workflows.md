# Workflows

Un workflow enchaîne des étapes confiées à des **experts** : on lui donne une tâche, une PR ou un ticket, il planifie, écrit, fait relire, s'arrête où tu décides — et laisse une **branche** ou un **rapport**. Les choix de conception sont dans l'[ADR-0017](adr/0017-workflows-multi-agents.md) et, pour ce qui suit, l'[ADR-0021](adr/0021-workflows-qui-livrent.md).

## Commencer par un gabarit

L'onglet Workflows s'ouvre sur une **galerie** : des workflows prêts à lancer. **Run…** copie le gabarit dans ta bibliothèque (avec ses experts) et ouvre la feuille de lancement ; **Customize** l'ouvre dans l'éditeur. Un gabarit copié est à toi : modifie-le, duplique-le.

| Gabarit | Ce qu'on lui donne | Ce qu'il laisse |
|---|---|---|
| **Réaliser une tâche** | Une tâche | Une branche relue. Un développeur explore et propose un plan ; tu dis `go`, `à revoir` (avec un commentaire) ou `arrêter` ; il implémente, lance les vérifications du projet, commite ; un relecteur indépendant relit le diff et renvoie le travail s'il le faut, deux fois au plus. |
| **Corriger jusqu'au vert** | Ce qui échoue (tests, lint, build) | Une branche verte. Le développeur reproduit, corrige, relance — trois tours au plus ; un relecteur vérifie que le vert n'a pas été obtenu en affaiblissant un test. |
| **Relire une PR** | Une PR | Une review dans l'onglet de la PR. Un analyste dit ce que la PR veut faire ; trois relecteurs en parallèle (exactitude, sécurité, tests) ; un lead vérifie chaque retour dans le code et propose le verdict. |
| **Enquêter sur un bug** | Un symptôme | Une cause prouvée et un plan de correction, contestés par un second avis. Ne modifie rien. |

## Où travaille un run

- **Sur sa propre branche** (« its own branch ») : le run crée un worktree sur une branche `loom/<tâche>` et toutes ses étapes y travaillent. Ton dossier ne bouge pas, rien n'est poussé. À la fin, l'en-tête du run donne la branche et ce qui a changé ; **Open a session there** ouvre une session dans ce worktree pour relire le diff, commiter, pousser, ouvrir la PR.
- **Dans le projet** (« reads the project ») : le dossier du projet, ou le checkout en lecture seule d'une PR. Les étapes lisent et rapportent.

Ça se règle dans l'éditeur, panneau de droite quand aucune étape n'est sélectionnée (« Where its runs work »). Un workflow sur branche ne charge pas de PR.

Les étapes qui **écrivent** sont des sessions visibles : tu les suis dans Sessions et dans Mission Control, elles demandent leurs permissions comme toute session, tu peux leur répondre ou reprendre la main. Les étapes qui **jugent** tournent en headless, avec un expert en lecture seule.

## Une étape qui poursuit une conversation

Par défaut, chaque étape est un nouvel agent, à chaque passe. Dans l'éditeur, **Conversation** change ça :
- **Its own** : relancée (une reprise « ↺ »), l'étape garde ce qu'elle a lu et fait ;
- **Carries on from …** : elle continue la conversation d'une étape d'avant, de même mode.

C'est ainsi que, dans « Réaliser une tâche », le plan, l'implémentation et les corrections sont le travail d'un seul développeur, pendant que le relecteur reste un regard neuf à chaque tour. Une session fermée, occupée ou qui attend ta réponse depuis trois minutes n'est pas forcée : l'étape ouvre la sienne.

## L'onglet Workflows

- **Workflows** : ta bibliothèque. Un clic ouvre l'éditeur ; un double-clic renomme ; le menu contextuel lance, duplique, exporte (avec ses experts et connecteurs, sans secret) ou supprime. Le `+` part d'un gabarit, crée avec l'IA, crée un workflow vide ou importe un fichier `.loom-workflow.json`. La bibliothèque démarre vide : Loom n'y met rien de lui-même. Une bibliothèque plus ancienne perd une fois ce qu'elle avait reçu (la « PR review — 3 passes », ses six experts, les connecteurs Atlassian), seulement ce qui est resté tel quel et dont rien d'autre ne se sert.
- **Runs** : l'historique, chaque run appelé par sa tâche ou sa PR, avec sa branche. Un run se lit comme une **liste** : la tâche, la branche et les changements, puis chaque étape dans l'ordre — son état, sa passe, son verdict, sa durée ; un clic déplie sa réponse, **Session** ouvre celle d'une étape visible. **Graph** montre le run sur le graphe (les étapes s'allument, « pass 2 »…) ; **Report** ouvre le rapport, **Log** le journal, le dossier contient tout.
- **Library** : experts, jeux de règles et connecteurs — ce dont les étapes se servent —, repliés tant qu'on n'en a pas besoin : un gabarit apporte les siens.
- En bas : combien d'étapes tournent à la fois dans un run, et le modèle par défaut.

## L'éditeur

Glisser une étape depuis la palette (ou cliquer dessus), relier le point de droite d'une étape au point de gauche d'une autre. **Plusieurs liens sortants s'exécutent en parallèle, plusieurs liens entrants attendent tous.** ⌘Z / ⇧⌘Z annulent et rétablissent ; tout est enregistré au fil de l'eau. Les problèmes (une étape sans prompt, un lien qui ferait un cercle, une variable qui ne vient de nulle part) s'affichent sur les étapes ; **Run…** reste grisé tant qu'il reste une erreur.

| Étape | Rôle |
|---|---|
| **Start** | Le départ, et ce qui peut lancer le workflow : le bouton Run (⌘K), l'onglet d'une PR, une clé Jira seule, une review planifiée. |
| **Context** | Charge sans LLM : la PR (corps, fichiers, conversation, checks — et son worktree en lecture seule), le ticket Jira (lu par claude à travers un connecteur Atlassian), le repo (arborescence, README, fichiers touchés). |
| **Agent** | Une étape pour un expert : un prompt, et les **champs** de sa réponse — claude répond un seul objet JSON, vérifié, redemandé une fois s'il ne colle pas. Headless (`claude -p`) ou dans une **session visible** de Loom. |
| **Condition** | Prend le chemin Oui ou Non selon une valeur (`steps.coherence.stable` est vrai…). |
| **Loop** | Relance des étapes plus haut — toutes celles entre elles et la boucle — **au plus** N fois de plus (0 à 5), et s'arrête plus tôt quand une condition tient. |
| **Artifact** | Écrit le rapport, dans un thème de Loom ; peut remplir l'onglet de la PR (résumé, commentaires en attente, verdict suggéré). |
| **Approval** | Tu décides : le run attend, une notification part, un bandeau sur le run propose tes réponses et un commentaire. Ta réponse est un verdict. |
| **For each** | Un agent (écrit sur place ou un bloc) lancé pour chaque élément d'une liste (`steps.repo.touched`…), 30 au plus, quelques-uns à la fois ; les réponses sont rassemblées, le verdict est le pire des leurs. |
| **Command** | Une commande (tests, lint) dans le dossier du run ; son code de sortie donne `pass` ou `fail`. |

## Blocs, règles, verdicts ([ADR-0019](adr/0019-blocs-regles-verdicts.md))

- **Mes blocs** : sous la palette, tes propres cases. Le `+` en crée un ; ✎ l'édite (prompt, champs, verdict, expert, règles) ; « Make a block of this step » en fait un d'une case Agent. Glisser ou cliquer un bloc le pose. Une case posée est **liée** à son bloc : le modifier change toutes ses utilisations. Chaque case posée ajoute ses **consignes** et ses **règles propres**, et peut changer d'expert ou de modèle. Un run garde les blocs tels qu'au lancement.
- **Règles** : une liste de phrases sur un bloc, une case, un lien (elles valent pour la case d'arrivée quand le run prend ce lien) ou une reprise. Les **jeux de règles** (section Rules de la barre latérale) se cochent partout. Elles vont dans le prompt système de l'étape, rangées par provenance.
- **Verdict** : une case Agent peut « donner un verdict » : des options, la meilleure d'abord (`ok`, `à revoir`, `bloquant`). Une validation humaine, une commande et un « pour chaque » en donnent un aussi.
- **Liens conditionnels** : cliquer un lien → « Taken » : toujours, « If ok », … ou « Otherwise » (ce qu'aucun autre lien ne prend).
- **Reprises** : tracer un lien d'une case à verdict **vers une case plus haut** (ou vers elle-même) crée une reprise : « ↺ à revoir ≤2× ». Sur ce verdict, toutes les étapes de la cible jusqu'à la case repassent, avec les règles de la reprise et la raison du verdict ; au plus N fois, puis la case suit ses liens vers l'avant (prévois un « Otherwise »).
- **Commandes** : jamais de `{{…}}` dans la ligne ; elle lit `$LOOM_PR_NUMBER`, `$LOOM_PR_BASE`, `$LOOM_PR_HEAD`, `$LOOM_PR_HEAD_SHA`, `$LOOM_REPO_PATH`, `$LOOM_RUN_FOLDER` (le seul dossier où écrire : le worktree d'une PR est en lecture seule). Sur une PR, elle **exécute le code de la PR** : coche « Run it on pull requests » dans la case, sinon le run refuse de démarrer.

### Ce qu'un prompt peut citer

Cliquer une variable sous le prompt l'insère :

- `{{steps.<étape>.<champ>}}` : un champ de la réponse d'une étape d'avant ; `{{steps.<étape>.text}}` sa réponse en texte.
- `{{previous.<étape>}}` : sa réponse à la passe précédente (vide à la première) — c'est ainsi qu'une relance tient compte des retours ; `{{history.<étape>}}` toutes les passes d'avant.
- `{{in.text}}` : les réponses des étapes juste avant, en texte ; `{{in.<champ>}}` leurs champs — ce qu'un bloc utilise, puisqu'il ne connaît pas le workflow où il est posé. `{{item}}`, `{{index}}` dans un « pour chaque ». `{{steps.<étape>.verdict}}` le verdict d'une étape.
- `{{run.task}}` : la tâche saisie au lancement — un workflow qui la cite la demande, et ne part pas sans ; `{{run.title}}` sa première ligne ; `{{run.note}}` la note ; `{{run.branch}}` et `{{run.base}}` la branche d'un run sur branche et le commit dont il est parti (`git diff {{run.base}}` : ce que le run a changé).
- `{{pr.number}}`, `{{pr.title}}`, `{{pr.url}}`, `{{pr.author}}`, `{{pr.base}}`, `{{pr.head}}`, `{{pr.body}}` ; `{{ticket.key}}` ; `{{repo.name}}`, `{{repo.path}}` ; `{{iteration}}` (le numéro de passe).

## Experts

Un expert = des **instructions** ajoutées au prompt système de claude (`--append-system-prompt`), un **modèle** (`opus`, `sonnet`, `haiku` ou un identifiant), des **skills** (lues dans `~/.claude/skills` et `.claude/skills` du projet, injectées dans ses étapes seulement), des **connecteurs**, et les **outils** qu'il peut utiliser. Une étape headless n'a personne pour répondre à une demande de permission : ce qui n'est pas listé est refusé. Par défaut : lecture, recherche, et les commandes `git` / `gh` en lecture seule. Une étape peut ajouter ses propres skills et connecteurs à ceux de son expert.

Les gabarits apportent les leurs : **Développeur** (le seul qui écrit — édition et shell —, sur la branche du run), **Relecteur**, **Enquêteur**, **Analyste**, **Sécurité**, **Tests**, **Lead** (tous en lecture seule). Ce sont des experts comme les autres : change leurs instructions, leur modèle, leurs skills.

## Connecteurs

- **Atlassian — le serveur de ton Claude Code** : le serveur MCP distant d'Atlassian, connecté une fois pour toutes en OAuth :

  ```sh
  claude mcp add --transport sse atlassian https://mcp.atlassian.com/v1/sse
  ```

  puis `/mcp` dans une session claude pour se connecter. Les étapes qui l'utilisent voient aussi tes autres serveurs MCP ; seuls les outils de celui-ci leur sont autorisés.
- **Atlassian — mcp-atlassian avec un jeton d'API** : Loom démarre [`mcp-atlassian`](https://github.com/sooperset/mcp-atlassian) (il faut `uv`) avec `JIRA_URL` (`https://<site>.atlassian.net`), `JIRA_USERNAME` (ton e-mail) et `JIRA_API_TOKEN` (créé sur id.atlassian.com), gardés au Trousseau.
- **Un serveur MCP** : une commande (arguments, variables d'environnement) ou une URL HTTP (en-têtes). Écrire `{{secret:NOM}}` là où une valeur doit venir du Trousseau ; le formulaire propose alors de la saisir.

**Run a test** lance claude avec ce seul connecteur et affiche les outils qu'il apporte.

## Lancer

- **Run…** dans la galerie ou l'éditeur, ⌘K « Run workflow: … », ou le menu contextuel. La feuille ne demande que ce que le workflow lit : **la tâche** (⌘↵ lance), le projet, la PR, la clé Jira (sinon trouvée dans le titre, la branche ou le corps de la PR), une note. Elle dit où le run travaillera — la branche qu'il créera — et son estimation (nombre de runs claude, ordre de grandeur en dollars) avant de lancer.
- **Depuis une session** : `loom_library_run_request` ouvre cette feuille préremplie (workflow, projet, tâche) ; rien ne part sans ton clic.
- **Depuis l'onglet d'une PR** : le menu **Workflow** lance un workflow sur cette PR, ou rouvre un de ses runs.
- **Planifié** : dans Réglages › Scheduled reviews, « Review with » choisit un workflow plutôt que la review intégrée ; il tourne sur chaque PR choisie.

## L'orchestrateur

Un workflow peut avoir un **orchestrateur** ([ADR-0018](adr/0018-orchestrateur-de-workflow.md)) : une session claude visible, lancée avec chaque run, qui le pilote. Il se règle dans l'éditeur, panneau de droite, quand aucune étape n'est sélectionnée :
- son expert ;
- son modèle ;
- ce qu'il doit surveiller ;
- son budget d'interventions ;
- les relances permises par étape ;
- si le rapport attend son feu vert.

- **Où le trouver** : Sessions › **Workflows**, un groupe par run (« PR review — 3 passes · PR #482 »), l'orchestrateur en tête puis les étapes visibles. Ou bien le bouton **Orchestrator** en haut d'un run. On lui parle comme à toute session. Il reste ouvert après le run.
- **Ce qu'il reçoit** : Loom lui écrit quand une étape finit (deux lignes), échoue, quand une boucle repart, quand une étape visible lui écrit, et à la fin du run. Ces messages arrivent seulement quand il est au repos, jamais au milieu de sa réponse.
- **Ce qu'il peut faire** (outils `loom_workflow_*`) :
  - lire l'état du run et la réponse d'une étape ;
  - **poser une question** à une étape : une étape visible la reçoit dans sa session, une étape headless reprend sa conversation (`claude -p --resume`) avec tout ce qu'elle avait lu ;
  - **relancer** une étape avec des consignes : elle repart avec sa réponse précédente, et les étapes après elle aussi ;
  - **sauter** une étape qui n'a pas tourné ;
  - **arrêter** le run.
- **Les points d'arrêt** : avant le rapport, si c'est coché, et avant de finir sur un échec. Le run attend une relance, un saut, `loom_workflow_proceed`, ou la fin de son tour, 15 minutes au plus. L'en-tête du run affiche alors « Waiting for the orchestrator ».
- **Les limites** :
  - questions, relances et sauts entament le budget du run ;
  - une étape ne se relance que tant qu'elle et la suite ne tournent pas, et dans sa limite de relances ;
  - l'orchestrateur n'atteint que son run, et seulement avec le jeton de sa session.
- **Sur le graphe d'un run** : chaque étape porte ce qu'il en a fait (« rerun », « asked », « skipped »).

Un workflow importé peut apporter son orchestrateur avec l'expert qui le tient (export avec ses experts et connecteurs).

## Construire avec un agent ([ADR-0020](adr/0020-propositions-d-agent.md))

- **✦ Create with AI** (le `+` des Workflows, ou l'écran vide), **✦ Improve with AI** (menu d'un workflow, en-tête de l'éditeur) : une session « Workflow builder » s'ouvre, rangée sous Sessions › Workflows. Elle te pose ses questions, lit la référence du format, construit — l'éditeur montre le workflow à mesure.
- **N'importe quelle session** peut aussi lire et proposer : outils `loom_library_*` (et `loom library …` en CLI) — la référence, ce qui existe, valider un workflow, enregistrer workflow / bloc / jeu de règles / expert / review planifiée, ouvrir la feuille Run préremplie. Les connecteurs restent en lecture seule. Réglages › Agents › « Workflow tools in every session » les coupe.
- **Tout ce qu'un agent enregistre est une proposition** : rien ne tourne, aucune planification ne part, tant que tu n'as pas validé. Section **To review** en tête de l'onglet Workflows : qui, quand, ce qui change (les commandes et les outils d'expert ajoutés en rouge), **Validate**, **Revert** (la version d'avant, ou supprimer une création), **Open**. Le bandeau de l'éditeur et les Réglages › Scheduled reviews font de même. Modifier une proposition ne la valide pas.

## Le rapport

Un fichier HTML autonome dans le dossier du run, animé (apparitions, compteurs, frise ; `prefers-reduced-motion` respecté). Le gabarit « Rapport de review de PR » cherche les champs par leur nom, quel que soit le nom des étapes : `intent`, `readingOrder`, `ticketCriteria`, `risks`, `questions`, et la réponse consolidée qui porte `verdict` et `findings` (avec `summary`, `stable`, `dropped`, `changes`). Les réponses avec `findings` mais sans verdict sont les experts. Le gabarit « générique » montre chaque étape.

Il porte **un thème de Loom** : couleurs par rôle (accent → liens et boutons ; couleur des en-têtes de groupe → accent de marque ; fond du contenu → bandeau et pied de page ; danger / « à toi » / « idle » → bloquant / à corriger / OK), polices, rayon et logo pris dans le volet « Reports » du thème (Réglages › Theme). Un thème d’exemple (Acme) est prêt : **Import a theme file…** → `docs/themes/acme.json`, puis y coller le logo SVG.

## Le format

Un workflow est un fichier JSON lisible — `nodes` (`id`, `title`, `type`, `position`, `config`), `edges` (`from`, `to`, `branch` pour les sorties d'une condition) et `workspace` (`project` ou `worktree`). Une étape agent peut porter `continues` : l'identifiant de l'étape dont elle poursuit la conversation. L'éditeur se reconstruit par `scripts/build-workflow-editor.sh` après une modification de `WorkflowEditor/src`.
