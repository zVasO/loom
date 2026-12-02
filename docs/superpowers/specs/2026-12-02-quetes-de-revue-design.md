# Les quêtes de revue (onglet Quêtes)

Date : 2026-12-02 · Statut : proposé, à relire avant le code · ADR-0027 · Maquettes : artefact « Quêtes de revue Loom »

## But

Une seule interface pour toutes les PR à relire, où chaque revue se joue comme une
partie courte : un pari, des manches sur le vrai diff avec une question chacune, un
boss, un verdict, puis des commentaires qu'on publie d'un clic. On garde la rigueur
du skill `review-quest` (une partie amusante mais fausse est pire que pas de partie)
et on ajoute ce qu'une page isolée ne sait pas faire : le tableau de toutes les PR,
la reprise, la discussion d'un point avec la session qui a lu la PR, la publication.

## Décisions proposées

- **Onglet Quêtes** à côté de PRs, sur le même catalogue de PR (ADR-0027).
- **La session de revue visible prépare la partie** dans le worktree en lecture
  seule de la PR, puis reste dans le tiroir pour la discussion.
- **Loom valide la partie** avant de la montrer ; une erreur repart à la session.
- **Publication par le relecteur seulement**, en une revue GitHub avec son verdict.
- **Points sur les défauts trouvés**, saison mensuelle, pas de série quotidienne.

## Où ça vit

`MainTab.quests`, entre `prs` et `workflows`, raccourci ⌘3 s'il est libre. L'onglet a :

- un **rail** : À relire pour moi, En cours, Terminées, puis un groupe par projet, puis
  le Carnet (saison, distinctions) ;
- le **tableau** des quêtes de la portée choisie ;
- l'**écran de jeu** d'une quête, un écran à la fois, avec le parcours à gauche ;
- le **tiroir** de la session de revue, à droite, ouvert à la demande (⌘⇧D).

Depuis l'onglet PRs, une ligne de Browse et l'en-tête d'un onglet de Review gagnent
« Jouer la revue » ; depuis une quête, « Ouvrir dans PRs » montre le diff complet.

## Le modèle

Nouveau module `LoomReviewQuest` (pur, testé), qui dépend de `LoomGit` pour le diff.

```swift
/// Le contenu d'une partie, tel que la session le rend (format du skill, v2).
struct Quest: Codable, Equatable {
    var format: Int                  // 2
    var meta: Meta                   // titre, dépôt, PR, head_sha, ticket, level
    var mission: Mission             // besoin, need_inferred, critères, minutes
    var prediction: Prediction       // 3 ou 4 zones, hot, reveal
    var extracts: [Extract]          // code hors diff : fichier, from, to, note
    var rounds: [Round]              // 1 à 12
    var boss: Boss?
    var quick: [QuickFile]
    var coverage: [Coverage]         // un statut par critère
    var verdict: Verdict             // changements, discuter, approuver
    var comments: [Comment]          // prêts à poster
}

/// Ce que Loom garde d'une partie, en base.
struct QuestRecord: Codable, Identifiable {
    var id: UUID
    var projectID: ProjectID
    var prNumber: Int
    var headSHA: String              // clé de la partie : un nouveau head, une nouvelle partie
    var level: Int                   // 1 si la PR n'est pas découpée
    var sessionID: SessionID?        // la session qui l'a préparée
    var quest: Quest?                // nil tant qu'elle se prépare
    var state: State                 // preparing, ready, playing, finished, published, stale
    var progress: Progress           // écran courant, réponses, confiance, indices, trouvailles
    var points: Int
    var createdAt: Date
    var finishedAt: Date?
}

struct Answer: Codable {
    var roundID: String
    var choice: String               // id d'option, "true"/"false", ou "R:34" pour une ligne
    var confidence: Confidence       // bet, fairly, sure
    var correct: Bool
    var hinted: Bool
    var points: Int
}

struct Finding: Codable {            // « J'ai trouvé autre chose »
    var file: String
    var line: Int
    var side: Side
    var severity: Severity
    var note: String
    var inAnalysis: Bool             // vrai si la partie la contenait déjà
    var kept: Bool                   // gardée au débrief
}
```

Un fichier `review-quests.json` dans le dossier de support (`QuestStore`), un
enregistrement par PR avec ses niveaux et leur progression. La saison du mois
(`QuestSeason`) se calcule à la lecture depuis ces enregistrements. Le diff sur lequel
la partie est numérotée est écrit dans `.loom-review/quest.diff` du worktree.

## Préparer une partie

1. « Préparer » sur une carte appelle `startPRReview` sans ouvrir l'onglet PRs : même
   worktree, même session si elle existe (`reviewLaunchTask`), même marque de session
   non fiable.
2. Loom installe `/review-quest` dans le worktree (`.claude/commands/review-quest.md`),
   rendu comme `/setup-pr-review` à partir d'un modèle modifiable dans les Réglages,
   puis tape `/review-quest <n>`.
3. La commande demande la phase 1 du skill (besoin, diff complet, appelants, chemins
   jumeaux, matrice de couverture, points chauds), puis la partie, rendue par
   `loom_quest_submit { quest }`. Le diff de référence est celui que Loom a déjà
   (`git diff -M -U10 base...head` du worktree), pas celui de la session.
4. Loom valide. Erreur : la réponse de l'outil liste les erreurs, comme `quest.py
   build`, et la quête reste `preparing`. Succès : la quête passe `ready`, une
   notification le dit si l'onglet n'est pas affiché, et la session reçoit « Partie
   acceptée, attends le relecteur ».
5. PR de plus de ~400 lignes modifiées (hors fichiers générés) : plusieurs niveaux, un
   `loom_quest_submit` par niveau, jouables dans l'ordre.

La session peut aussi être lancée depuis l'onglet PRs et la partie demandée plus tard :
`/review-quest` se tape à la main.

### Ce que Loom vérifie

Le validateur reprend les règles de `quest.py` (format.md §10) :

- erreurs : fichier, hunk, extrait ou critère inconnu ; manche de plus de 100 lignes
  affichées ; réponse `line` hors des lignes affichées ; lien ou commentaire vers une
  ligne absente du diff et des extraits ; capsule absente de la banque ; valeurs hors
  des énumérations ; champs obligatoires vides ; `head_sha` différent du head du
  worktree ; plus de 12 manches ;
- avertissements, rendus à la session sans bloquer : ligne modifiée affichée nulle
  part, plus de 80 lignes dans une manche, boss absent, PR de plus de 400 lignes sans
  niveau.

La banque des capsules (`science.md`) est embarquée dans Loom, en ressource du module.

## Les écrans

Chaque écran reprend la page du skill, dans la charte de Loom (surfaces, accent,
mono en capitales pour les données). L'or est réservé aux points et aux distinctions,
les couleurs de sévérité aux sévérités.

| Écran | Contenu | Remarques |
|---|---|---|
| Tableau | Une carte par PR : taille (I à III), dépôt, +/−, ticket, durée estimée, état, barre de progression | États : Préparer, Préparation…, Prête, Manche n/N, À rejouer, Envoyée. Tri : attente de moi d'abord, puis la plus ancienne |
| Mission | Besoin, critères d'acceptation, bandeau « besoin déduit » si `need_inferred` | Les critères s'allument au fil des manches |
| Prédiction | 3 ou 4 zones, mise avec confiance | La carte se retourne au débrief |
| Manche | Accroche, cartes de code (diff ou extrait), une question, confiance, Valider, Passer | Types : line, output, truefalse, qcm, criterion |
| Boss | Trouver (2 essais), Qualifier, Corriger (texte libre), Analyse | Le correctif rejoint les commentaires |
| Lecture rapide | Fichiers sans enjeu, repliés | |
| Verdict | Le relecteur choisit d'abord, puis voit l'analyse et la couverture | Son verdict sert à la publication |
| Débrief | Radar des trouvailles, calibration, prédiction comparée, commentaires à cocher, Publier | Les commentaires sont éditables |
| Carnet | Saison, défauts par sévérité, calibration, distinctions, parties passées | |

« J'ai trouvé autre chose » (touche F) est disponible sur tous les écrans de code :
cliquer une ligne, choisir une sévérité, écrire une note. Si la ligne n'est pas dans
l'analyse, la trouvaille vaut « Œil de lynx » quand elle est gardée au débrief.

Le code s'affiche avec le rendu de l'onglet PRs (`DiffPipeline`, coloration
existante). Une ligne cliquable pour une question `line` est focalisable au clavier.

## Discuter d'un point

« Discuter de ce point » (D) ouvre le tiroir et tape dans la session un message de
cette forme, puis laisse le curseur dans le champ pour que le relecteur écrive sa
question :

```
[Quête PR #482 · manche 3 « La règle isolée » · devis.class.php:30-55 · avant réponse]
Question posée : Avec un plafond de 30, que renvoie appliquer(45) ?
Le relecteur demande un indice : aide-le sans donner la réponse.
```

Après la réponse, le préfixe donne la réponse choisie, la confiance et le résultat, et
la consigne devient « explique ou discute ». Une ligne sélectionnée dans le code
remplace la plage par cette ligne.

Ce que la discussion peut produire, par l'outil `loom_quest_note` (session de revue
seulement, quête de sa PR seulement) :

- `comment` : un commentaire ajouté à la liste du débrief (fichier, ligne, type, texte) ;
- `void_round` : la session reconnaît que sa réponse était fausse. La manche est
  annulée pour tout le monde, sans perte de points, et le débrief le signale.

Le relecteur peut aussi tout faire à la main dans le débrief.

## Points

| Moment | Points |
|---|---|
| Bonne réponse, manche `info` | +10 |
| Bonne réponse, défaut mineur, important ou bloquant | +20, +40, +80 |
| Confiance « Sûr » juste / fausse | ×1,5 / −10 |
| Indice demandé avant la réponse | moitié des points de la manche |
| Œil de lynx (trouvaille gardée, hors analyse) | +60 |
| Boss : ligne, sévérité, correctif écrit | +50, +30, +20 |
| Revue publiée | +20 |

Distinctions : Œil de lynx, Boss au premier essai, Calibré (dix « Sûr » justes de
suite), Jumeaux (un chemin jumeau trouvé par soi-même). Les capsules « Pourquoi ça
marche » viennent de la banque du skill, une sur deux manches au plus.

## Publier

Les commentaires cochés deviennent des `DraftComment` de la PR (le même stockage que
l'onglet PRs : un brouillon commencé dans l'un se voit dans l'autre). « Publier »
envoie une revue avec le verdict du relecteur (`changements` → REQUEST_CHANGES,
`discuter` → COMMENT, `approuver` → APPROVE) et un résumé modifiable. Le texte publié
ne contient aucun vocabulaire de jeu. La quête passe `published`.

## Clavier et accessibilité

`1`–`4` (lus par `keyCode`, AZERTY sans Maj), `P`/`A`/`S` pour la confiance, Entrée,
`R` (passer), `D` (discuter), `F` (trouvaille), `←`/`→`, Échap. Focus sur le titre de
chaque écran, annonces VoiceOver pour le résultat et le score. Mouvement réduit :
fondus courts, pas de particules ni de balayage.

## Tests

- `QuestDecodingTests` : le `quest.json` de l'exemple du skill se lit ; format inconnu refusé.
- `QuestValidatorTests` : chaque erreur et chaque avertissement de la liste, sur un
  petit diff ; parité avec `quest.py` sur l'exemple (mêmes erreurs, mêmes avertissements).
- `QuestScoringTests` : barème, multiplicateur, indice, manche annulée, saison.
- `QuestToolTests` : `loom_quest_submit` refusé hors session de revue ou pour une autre PR.
- Tournée des thèmes : tableau, manche et débrief ajoutés aux écrans capturés.

## Livraison

1. **Le moteur** : `LoomReviewQuest` (modèle, validateur, barème), `loom_quest_submit`,
   la commande `/review-quest`, le fichier `review-quests.json`. Une partie se prépare et se valide ; elle
   s'affiche en lecture seule dans l'onglet PRs (pour vérifier le contenu).
2. **L'onglet** : tableau, écrans de jeu, débrief, publication.
3. **La discussion et la progression** : « Discuter de ce point », `loom_quest_note`,
   Carnet, distinctions, préparer en lot.

## Questions ouvertes

- Le 3e mode de l'onglet PRs plutôt qu'un onglet à part : écarté ici, à confirmer.
- Préparer automatiquement les PR qui arrivent dans « en attente de moi » (comme une
  review planifiée) ou toujours sur un clic.
- Garder la génération de la page HTML depuis Loom (« Exporter la partie ») pour la
  jouer hors de l'app.
