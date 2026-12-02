# L'Arène (onglet Workflows)

Date : 2026-12-02 · Statut : validé par l'utilisateur (dans l'app plutôt qu'en extension, modèle choisi par combattant, écran de stats à la fin) · ADR-0026

## But

Donner la même tâche à 2 à 4 agents en même temps, chacun sur sa branche, puis
les comparer sur pièces : ce qu'ils ont changé, si les tests passent, combien
de temps et d'argent ça a coûté. La personne garde le meilleur, les autres
disparaissent. C'est la réponse à « Opus ou Sonnet pour ça ? » et à « cette
consigne aurait-elle donné mieux ? », sans rien retenir de mémoire.

## Décisions prises

- **Natif, posé sur les workflows.** Un combattant est un `WorkflowRun` sur son
  propre worktree ; l'arène les groupe et les compare (ADR-0026).
- **Modèle par combattant**, plus une approche facultative (consigne en plus).
  Le modèle du combattant passe devant ceux des étapes et des experts.
- **Départ commun** : tous les worktrees partent du même commit, noté dans l'arène.
- **Pas de validation humaine en cours de route** ; le jugement se fait à la fin.
- **Écran de stats** à la fin de l'arène, puis « Garder celui-ci ».
- **Rien n'est poussé** sans la personne, comme pour un run (ADR-0021).

## Le modèle

```swift
struct Arena: Codable, Identifiable {
    var id: UUID
    var task: String                 // les mots de la personne
    var projectID: ProjectID
    var workflowID: UUID             // par défaut le gabarit « Combat »
    var baseRevision: String         // commit de départ commun
    var combatants: [Combatant]      // 2...4
    var trial: Trial?                // l'épreuve commune
    var judge: JudgeConfig?          // nil : pas de juge
    var status: Status               // preparing, fighting, trial, judging, done, settled
    var startedAt: Date
    var finishedAt: Date?
    var winnerID: UUID?              // posé par « Garder celui-ci »
}

struct Combatant: Codable, Identifiable {
    var id: UUID
    var name: String                 // « Opus », « Sonnet prudent »… ; nomme la branche
    var model: String                // alias ou identifiant
    var approach: String?            // ajouté aux consignes de ses étapes agents
    var runID: UUID?                 // le WorkflowRun créé au lancement
    var trialResult: TrialResult?
    var stats: CombatantStats?       // figé à la fin du combattant
}

struct Trial: Codable {
    var command: String              // ex. « swift test », « npm test »
    var timeoutSeconds: Int          // 600 par défaut
    var parallel: Bool               // false par défaut
}

struct TrialResult: Codable {
    var exitCode: Int32
    var duration: TimeInterval
    var outputTail: String           // 200 dernières lignes, pour l'écran et le juge
    var passed: Int?                 // si la sortie se lit (XCTest, swift-testing, jest, vitest, pytest)
    var failed: Int?
}
```

Côté runs : `RunInputs.modelOverride: String?`, `RunInputs.approach: String?`,
`RunInputs.baseRevision: String?` (le commit d'où part le worktree du run),
`RunInputs.branchSlug: String?` (sa branche, `loom/arena-<tâche>-<combattant>`),
`WorkflowRun.arenaID: UUID?`. Tous facultatifs, décodés absents comme avant.

Dans le code, l'arène porte `workflowID: UUID?` (nil : « Combat ») et
`trialCommand: String?` ; `Trial`, `TrialResult`, `CombatantStats` et le juge
arrivent avec les étapes 2 et 3 de la livraison.

Priorité du modèle pour une étape agent : `modelOverride` > `AgentConfig.model`
> `Expert.model` > défaut de claude. L'orchestrateur d'un run (ADR-0018), s'il y
en a un, garde son propre modèle : il ne fait pas partie du combat.

## Lancer une arène

Entrées : bouton « Arène » dans l'onglet Workflows, « Nouvelle arène » dans ⌘K,
et outil MCP `loom_library_arena_request` (préremplit la feuille, ne lance
jamais seul, comme `loom_library_run_request`).

La feuille demande :

1. **La tâche** et le projet.
2. **Les combattants**, une ligne chacun : nom, menu du modèle (Opus, Sonnet,
   Haiku, « Autre… » pour un identifiant), approche facultative. Deux lignes
   par défaut, Opus et Sonnet ; « + Combattant » jusqu'à quatre.
3. **Le workflow joué** : « Combat » par défaut, ou un workflow de la
   bibliothèque sur branche et sans validation humaine (les autres sont grisés,
   avec la raison).
4. **L'épreuve** : la commande, préremplie si Loom la reconnaît dans le projet
   (`Package.swift` → `swift test`, `package.json` → son script `test`,
   `pytest.ini`/`pyproject.toml` → `pytest`, `Cargo.toml` → `cargo test`).
   Facultative.
5. **Le juge** : case à cocher, modèle du juge (Sonnet par défaut).
6. **L'estimation** : coût estimé par combattant avec le prix de son modèle,
   et le total. Le bouton dit « Lancer 3 combattants · ~2,40 $ ».

Au lancement : Loom note `HEAD` du projet comme `baseRevision`, crée un worktree
par combattant depuis ce commit, et démarre les runs ensemble.

## Le gabarit « Combat »

Construit par Loom à chaque arène (`ArenaWorkflow.combat(trialCommand:)`) et
figé dans chaque run, comme tout run fige son workflow. Il n'entre pas dans la
bibliothèque : la commande d'épreuve fait partie de l'arène, pas du workflow.
Son expert est le « Développeur » des gabarits ; si la bibliothèque a le sien
(même identifiant), c'est le sien qui sert.

1. **Implémenter** : session visible, expert « Développeur » (outils
   d'écriture dans le worktree), la tâche et l'approche du combattant.
2. **Épreuve** : la commande de l'arène (`{{arena.trial}}`) dans le worktree.
3. **Si rouge** : l'étape 1 est poursuivie (`continues`) avec la sortie de
   l'épreuve, au plus 2 fois (« ↺ ≤2× »).
4. **Fin** : Loom commite ce qui reste non commité (message tiré de la tâche
   et du modèle), pour que le diff soit stable et comparable. C'est fait par le
   runner à la fin de tout run d'arène, quel que soit le workflow joué.

## Pendant le combat

L'onglet de l'arène montre une colonne par combattant : nom, modèle, état de son
run (étape en cours, passe), chronomètre, coût courant, diff courant
(fichiers, +/−), et un badge si sa session attend la personne. Cliquer une
colonne ouvre la session du combattant. « Arrêter » arrête un combattant
(il reste dans les stats, marqué abandonné) ; « Tout arrêter » arrête l'arène.

Un combattant qui échoue (erreur du run, épreuve rouge après ses passes) ne
bloque pas les autres : il finit avec son statut, et compte dans les stats.

## L'écran de stats

Affiché quand le dernier combattant a fini, ou à la demande pendant le combat
(chiffres provisoires, en italique).

**En tête**, la tâche, le commit de départ, la durée totale de l'arène, le coût
total, et les distinctions :

| Distinction | Règle |
| --- | --- |
| Le plus rapide | plus petit temps total, épreuve verte |
| Le moins cher | plus petit coût, épreuve verte |
| Le plus sobre | plus petit diff (lignes ajoutées + retirées), épreuve verte |
| Sans aide | aucune intervention humaine (permission ou question) |
| Choix du juge | meilleure note du juge, si juge |

Sans épreuve, les distinctions ignorent la condition « épreuve verte ».

**Le tableau**, une colonne par combattant, une ligne par chiffre ; le meilleur
de chaque ligne en gras :

| Groupe | Chiffre | Source |
| --- | --- | --- |
| Temps | Total (du départ à la fin du run) | `WorkflowRun.startedAt/finishedAt` |
| | Travail de l'agent | journal des transitions, temps en `working` |
| | Attente de la personne | journal des transitions, temps en `needs_input` |
| | Épreuve | `TrialResult.duration` |
| Coût | Coût estimé | `WorkflowRun.costUSD` + sessions visibles via `UsageLedger` |
| | Tokens entrée, sortie, cache | `UsageTurn` dédoublonnés `(message.id, requestId)` |
| | Tours | nombre de tours facturés |
| Travail | Appels d'outils, dont erreurs | `ClaudeActivity` |
| | Passes de correction | passes de l'étape 1 |
| | Interventions humaines | permissions et questions répondues |
| Résultat | Fichiers, +/−, commits | `RunChanges` |
| | Épreuve | verte/rouge, réussis/échoués si lus |
| | Note du juge | `JudgeVerdict`, si juge |

**Sous le tableau** :

- **Frise** : une barre par combattant sur un axe de temps commun, découpée par
  étape (implémenter, épreuve, correction), avec les attentes de la personne en
  hachuré. On voit d'un coup d'œil qui a tourné en rond.
- **Coût dans le temps** : une courbe cumulée par combattant.
- **Diffs** : la vue de diff de l'onglet Git, un sélecteur de combattant au-dessus,
  et un mode « deux côte à côte » pour comparer deux combattants fichier par fichier.
- **Avis du juge**, si juge : note sur 10 par combattant, forces, faiblesses,
  et une phrase de recommandation.

Les stats sont figées dans `CombatantStats` à la fin de chaque combattant : elles
restent lisibles après le retrait des worktrees, et l'arène se rouvre depuis
l'historique de l'onglet Workflows.

## Le juge

Étape headless lancée par Loom après les épreuves. Expert en lecture seule, sans
outils d'écriture ni shell. Il reçoit la tâche, et pour chaque combattant
anonymisé (A, B, C, D dans un ordre tiré au hasard) : le diff contre
`baseRevision`, le résultat et la fin de sortie de l'épreuve. Ni modèle, ni nom,
ni coût : il juge le travail, pas l'étiquette. Réponse JSON validée :

```json
{ "scores": [{ "id": "A", "score": 8, "strengths": "…", "weaknesses": "…" }],
  "recommendation": "B : même résultat que A avec un diff deux fois plus petit." }
```

Loom remet les vrais noms à l'affichage. Le coût du juge est compté à part.

## Garder un combattant

« Garder celui-ci » sur sa colonne :

1. L'arène note `winnerID` et passe à `settled`.
2. Loom ouvre une session claude dans le worktree du gagnant (relire, commiter,
   pousser, ouvrir la PR avec les actions habituelles).
3. Une feuille liste les worktrees des autres combattants qui seront retirés.
   Confirmer les retire ; leurs branches restent, avec un bouton « Supprimer les
   branches des perdants ».

« Aucun » est possible : l'arène passe à `settled` sans gagnant, et la même
feuille propose de tout retirer.

## Hors périmètre (pour plus tard)

- **Plan commun** : un seul plan validé par la personne, puis N implémentations.
- **Palmarès** : sur toutes les arènes d'un projet, victoires, coût et temps
  moyens par modèle. Les données sont déjà là (`ArenaStore`).
- **Autres agents** comme combattants (Codex, Gemini) quand leurs adaptateurs
  existeront.
- **Lecture des arènes par les extensions** (`arenas: ["read"]`).
- **Remix** : relancer une arène avec le gagnant comme point de départ.

## Tests

- `Arena` et `RunInputs` : décodage des anciens runs sans les nouveaux champs ;
  priorité du modèle (combattant > étape > expert).
- Validateur : refus en arène d'un workflow avec validation humaine ou sans worktree.
- Bout en bout avec un faux claude (comme les tests de workflows) : 3 combattants
  sur un vrai repo Git, même `baseRevision`, worktrees distincts, épreuve
  `swift test` sur un paquet minimal, stats calculées, gagnant gardé, worktrees
  des perdants retirés et branches conservées.
- Lecture des sorties de tests : un échantillon par format reconnu.
- Juge : anonymisation (aucun nom de modèle dans le prompt), JSON invalide refusé.

## Livraison

1. Modèle, stockage, priorité du modèle, gabarit « Combat », feuille de lancement,
   vue pendant le combat, « Garder celui-ci ».
2. Épreuve commune et écran de stats (tableau, distinctions, frise, diffs).
3. Juge à l'aveugle.
