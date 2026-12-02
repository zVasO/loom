# L'Arène : une tâche, plusieurs combattants, un gagnant choisi sur pièces

Un agent ne rend pas deux fois le même travail, et deux modèles encore moins. Aujourd'hui, pour savoir si Opus fait mieux que Sonnet sur *cette* tâche, ou si une autre consigne aurait donné un diff plus petit, il faut lancer les sessions à la main, retenir leurs coûts, ouvrir les diffs un par un et juger de mémoire. Personne ne le fait, donc on garde le premier résultat acceptable. Loom a déjà ce qu'il faut pour en faire un geste : un worktree par run (ADR-0021), des étapes confiées à des experts avec leur modèle (ADR-0017), des commandes (ADR-0019), le coût de chaque run, et la lecture des fichiers de claude (`ClaudeActivity`, `UsageLedger`).

## Décision

**L'Arène vit dans l'app, pas dans une extension.** Une extension ne peut ni lire un diff, ni lancer une commande, ni choisir le modèle d'une session, ni retirer un worktree, et chacun de ses lancements est confirmé (ADR-0011). Ouvrir ces permissions pour une seule fonction casserait l'isolation des extensions. L'Arène pourra plus tard exposer ses résultats en lecture aux extensions.

**Une arène est un groupe de runs de workflow.** `Arena` porte la tâche, le projet, le workflow joué, la révision de départ commune et 2 à 4 **combattants**. Chaque combattant est un `WorkflowRun` ordinaire, sur son propre worktree (`loom/arena-<tâche>-<combattant>`), parti du même commit. On ne crée pas de moteur parallèle au moteur de workflows : on lui donne un groupe et une comparaison.

**Le modèle se choisit par combattant.** `Combatant` porte un nom, un `model` (alias `opus`, `sonnet`, `haiku` ou identifiant), et une **approche** facultative (un texte ajouté aux consignes de ses étapes). Le modèle du combattant passe devant celui de chaque étape et de chaque expert, pour toutes les étapes agents de son run (`RunInputs.modelOverride`). Deux combattants peuvent avoir le même modèle : c'est ainsi qu'on mesure la variance, ou qu'on compare deux approches.

**On ne joue que des workflows sans validation humaine en cours de route.** Quatre combattants, ce serait quatre plans à valider pendant que les autres attendent. Loom joue par défaut « Combat », construit pour l'arène (implémenter, lancer l'épreuve, corriger jusqu'au vert dans une limite de passes, sans plan à valider). Le validateur refuse en arène un workflow qui contient une validation humaine. La personne juge une fois, à la fin, sur pièces.

**Une épreuve commune juge chaque combattant à l'identique.** Une commande du projet (tests, lint, build), relancée par Loom dans chaque worktree une fois le combattant fini, avec son code de sortie et sa durée. Les épreuves passent l'une après l'autre par défaut (ports, bases de test), en parallèle si on le coche.

**La fin d'une arène est un écran de stats, puis un choix.** Pour chaque combattant : temps total, temps de travail et temps d'attente, coût, tokens, tours, appels d'outils et erreurs, passes de correction, diff (fichiers, lignes ajoutées et retirées, commits), résultat de l'épreuve. Les meilleurs chiffres sont marqués (le plus rapide, le moins cher, le diff le plus sobre). Un **juge** Claude facultatif, en lecture seule et à l'aveugle (combattants anonymisés A, B, C), donne une note et ses raisons, sans jamais décider à la place de la personne.

**Garder un combattant ne pousse rien.** « Garder celui-ci » ouvre une session dans son worktree pour relire, commiter, pousser ou ouvrir la PR, comme à la fin d'un run (ADR-0021). Les autres worktrees sont retirés après une feuille de confirmation qui liste ce qui part. Leurs branches restent, supprimables en un clic.

Alternatives rejetées : une extension (voir plus haut) ; plusieurs sessions libres lancées côte à côte (rien de comparable : ni épreuve commune, ni départ commun, ni chiffres) ; un seul run avec une étape « pour chaque modèle » (un seul worktree pour tous, donc des combattants qui se marchent dessus) ; un juge qui choisit seul le gagnant (ce qui part en PR reste une décision humaine).

## Consequences

- `RunInputs.modelOverride`, `approach`, `baseRevision` et `branchSlug` sont nouveaux et facultatifs : un run sans eux se décode et tourne comme avant. La priorité devient combattant, puis étape (`AgentConfig.model`), puis expert, puis le défaut de claude.
- `WorkflowRun.arenaID` relie un run à son arène ; la liste des runs les regroupe sous elle.
- Les étapes qui écrivent sont des sessions visibles : une arène de quatre, c'est quatre sessions qui peuvent demander des permissions en même temps. L'expert du gabarit « Combat » autorise d'avance l'édition et le shell dans son worktree, comme le « Développeur » de l'ADR-0021.
- L'estimation de coût avant lancement est faite par combattant, avec le prix de son modèle, et additionnée.
- Les temps de travail et d'attente viennent du journal des transitions d'état des sessions (`working`, `needs_input`) ; les tokens et les tours, des fichiers de claude, dédoublonnés comme pour le bouton `$`. Rien ne sort de la machine.
- Une arène est conservée comme un run (`ArenaStore`, un fichier JSON par arène) ; ses stats restent lisibles après le retrait des worktrees.
