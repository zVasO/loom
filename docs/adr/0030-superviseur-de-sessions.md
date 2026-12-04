# Un superviseur de sessions : une session claude réveillée toutes les X minutes, qui propose

On jongle avec beaucoup de sessions : certaines attendent une réponse de notre part, d'autres celle d'un tiers (la PO sur un ticket, un relecteur), et on finit par ne plus savoir laquelle regarder. On veut une session claude qui, à intervalle réglable, passe tout en revue, dit ce qui nous attend, vérifie sur le ticket si la réponse attendue est arrivée, et range l'espace de travail (noms des sessions, sections). Décision : un **superviseur**, dans Réglages › Sessions › Supervisor, éteint par défaut.

## Décision

**En arrière-plan, sans session visible.** Chaque passage est un `claude -p` (`ClaudeOneShot`, comme les actions de fin de session de l'ADR-0029) lancé dans le dossier `supervisor/` du dossier de support : pas de fenêtre, pas de carte dans le sidebar, rien qui prenne le focus. Personne n'y répond à une demande de permission : ce qu'il peut utiliser est dit d'avance — lire (`Read`, `Glob`, `Grep`, les conversations de `~/.claude/projects` par `--add-dir`), écrire son rapport, les commandes `gh` en lecture (`gh issue view`, `gh pr view`…) —, plus les outils que l'utilisateur ajoute dans les Réglages, en général le serveur MCP de son tracker (`mcp__atlassian`). Le modèle se règle aussi. Une première version faisait tourner le superviseur dans une session visible gardée d'un passage à l'autre ; elle encombrait le sidebar et s'arrêtait sur les demandes de permission. Chaque passage repart à neuf : la continuité vient du brief, qui porte ce que le passage précédent a trouvé.

**Loom lui donne un brief, il rend un rapport.** Le brief (`brief.json`) liste les sessions que le sidebar montre — vivantes et fermées, pas archivées, 60 au plus, les plus récentes d'abord — avec titre, état, projet, branche, badges, section, workspace, le fichier de la conversation et ses 6 dernières lignes ; les sections ; ce que le passage précédent a trouvé ; les propositions refusées. Le rapport (`report.json`) donne, par session, un statut (`needs_you`, `waiting_on_others`, `unblocked`, `on_track`, `done`), ce qu'elle attend, une référence (le ticket) et un résumé ; et des propositions : renommer une session, ranger son workspace dans une section (créée s'il le faut) ou le remettre avec son projet. Le format est lu avec indulgence (`LenientJSON`) et borné ; une session inconnue, une proposition sans effet ou déjà refusée sont écartées.

**Il lit, il ne fait rien d'autre.** Le prompt et ses consignes lui interdisent de poster sur un ticket ou une PR, de committer ; ses outils pré-autorisés ne le permettent pas non plus. Il n'a pas de méthode d'API en plus : ce qu'il change passe par son rapport, que Loom applique avec les mêmes appels que le sidebar (`renameSession`, `fileWorkspace`, `createWorkspaceSection`).

**Ce qu'il range est une proposition** (comme l'ADR-0020), sauf si l'utilisateur coche « Rename and file sessions automatically » : les propositions s'appliquent alors dès le rapport lu, et le bloc garde un journal des changements. Une proposition refusée n'est plus proposée ; « Forget them » dans les Réglages l'oublie.

**Le prompt est éditable** dans les Réglages, avec `{{brief}}`, `{{report}}` et `{{auto}}` ; le prompt par défaut n'est pas stocké, pour qu'une amélioration arrive à qui ne l'a pas touché.

**Ce qui nous attend remonte.** Le bloc SUPERVISOR en tête du sidebar des sessions montre les sessions qui nous attendent ou dont la réponse est arrivée, puis celles qui attendent un tiers, puis les propositions (Apply, Dismiss, Apply all) et les derniers changements. Une notification part quand une session passe à `needs_you` ou `unblocked`.

## Conséquences

- Chaque passage coûte un appel claude avec le brief en entrée (le coût du dernier est affiché) ; l'intervalle va de 5 à 240 minutes (15 par défaut).
- Loom doit être ouvert ; un passage manqué pendant la veille part au réveil (horloge continue, comme les reviews planifiées).
- Un outil que les Réglages n'autorisent pas échoue en silence pendant le passage : le résumé dit ce qu'il n'a pas pu vérifier.
- Le déplacement d'une session d'un workspace à un autre n'est pas couvert ici : le superviseur range des workspaces entiers dans des sections.
