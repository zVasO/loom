# Les actions de fin de session : un claude en arrière-plan sur une copie de la conversation

Le bouton « When this session ends… » (↳) d'une session met en file un objectif : à la fin de la session, Loom en lance une nouvelle, visible, sur ce but. Il se règle session par session. On veut aussi des tâches qui reviennent **à chaque** fin de session, sans y penser : mettre à jour la note Obsidian du ticket sur lequel la session a travaillé, consigner ce qui a ralenti la session côté utilisateur (demandes floues, attentes implicites, affirmations fausses) pour améliorer sa façon de travailler avec claude. Décision : des **actions de fin de session**, globales, dans Réglages › Sessions › When a session ends.

## Décision

**Une action est un prompt, pas un script.** Nom, interrupteur, prompt avec des variables (`{{title}}`, `{{project}}`, `{{branch}}`, `{{directory}}`, `{{folder}}`, `{{session}}`, `{{transcript}}`, `{{date}}`, `{{datetime}}`, `{{state}}`), un dossier facultatif, un modèle facultatif. Les deux cas d'usage sont des préréglages — « Update the Obsidian note » et « Log what slowed the session » — qu'on ajoute d'un clic et dont on réécrit le prompt. Une commande shell a été écartée : ni la note du ticket ni le journal ne se déduisent sans lire la conversation, c'est un travail de claude.

**claude reprend une copie de la conversation, sans rien y ajouter.** À la fin d'une session (fermée, `exit`, ou morte), Loom lance pour chaque action `claude -p --resume <session native> --fork-session --no-session-persistence` (`ClaudeOneShot`, ADR-0015) dans le dossier de la session : claude sait tout ce qui a été dit sans qu'on lui passe un transcript, et la session reprise plus tard ne contient pas l'action. Le prompt passe par stdin, un prompt système ajouté dit que personne ne répondra.

**Ce que l'action peut toucher est borné.** Outils pré-autorisés : `Read`, `Edit`, `Write`, `Glob`, `Grep` ; le dossier de l'action (le vault) est ajouté par `--add-dir`. Tout le reste demanderait une permission que personne ne donnera, et échoue. Les hooks de l'utilisateur tournent comme pour tout claude ; ceux de Loom non (variables d'environnement de la session retirées).

**Les actions tournent l'une après l'autre**, pour qu'elles n'écrivent pas le même vault en même temps, en arrière-plan, sans session visible. Leurs 30 derniers passages (réussite, échec, réponse de claude, coût) sont listés sous les actions et gardés avec elles dans `session-end-actions.json` du dossier de support.

**Ce qui ne déclenche rien.** Une session sans conversation native (jamais utilisée), un agent autre que claude, une session pour laquelle l'utilisateur a décoché « …and run my end-of-session actions » dans le popover ↳, et par défaut les sessions de revue de PR (`PR #n`, `review`) et les étapes de workflow (`workflow`) — nombreuses, courtes, rarement la conversation de l'utilisateur ; une case par action les inclut.

## Conséquences

- Chaque fin de session coûte un appel claude par action, avec tout le contexte de la session en entrée (le cache de prompt en absorbe une partie). Le coût de chaque passage est affiché ; un modèle plus léger (`haiku`) se règle par action.
- Loom doit être ouvert : une action en cours quand Loom quitte est marquée échouée au lancement suivant, elle ne reprend pas.
- Une action qui a besoin d'autre chose que des fichiers (une API, un MCP) échoue faute de permission ; l'élargir passe par les réglages de Claude Code de l'utilisateur (`permissions.allow`), pas par Loom.
- Le popover ↳ et les actions coexistent : la suite mise en file démarre en même temps que les actions.
