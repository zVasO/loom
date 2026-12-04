# Un superviseur de sessions : une session claude réveillée toutes les X minutes, qui propose

On jongle avec beaucoup de sessions : certaines attendent une réponse de notre part, d'autres celle d'un tiers (la PO sur un ticket, un relecteur), et on finit par ne plus savoir laquelle regarder. On veut une session claude qui, à intervalle réglable, passe tout en revue, dit ce qui nous attend, vérifie sur le ticket si la réponse attendue est arrivée, et range l'espace de travail (noms des sessions, sections). Décision : un **superviseur**, dans Réglages › Sessions › Supervisor, éteint par défaut.

## Décision

**Une session visible, gardée d'un passage à l'autre.** À chaque passage, Loom tape le prompt du superviseur dans sa session (« Supervisor », badge `supervisor`, dossier `supervisor/` du dossier de support) : reprise si elle était fermée, relancée si elle a disparu. Rien n'est tapé dans un tour en cours ni par-dessus une demande de permission : le passage est sauté et le dit. Les actions de fin de session (ADR-0029) tournent en `claude -p` invisible ; le superviseur, lui, lit les tickets avec les outils MCP de l'utilisateur (Jira, Linear, GitHub…), qui demandent une permission qu'il faut pouvoir accorder une fois, et on peut lui parler entre deux passages.

**Loom lui donne un brief, il rend un rapport.** Le brief (`brief.json`) liste les sessions que le sidebar montre — vivantes et fermées, pas archivées, 60 au plus, les plus récentes d'abord — avec titre, état, projet, branche, badges, section, workspace, le fichier de la conversation et ses 6 dernières lignes ; les sections ; ce que le passage précédent a trouvé ; les propositions refusées. Le rapport (`report.json`) donne, par session, un statut (`needs_you`, `waiting_on_others`, `unblocked`, `on_track`, `done`), ce qu'elle attend, une référence (le ticket) et un résumé ; et des propositions : renommer une session, ranger son workspace dans une section (créée s'il le faut) ou le remettre avec son projet. Le format est lu avec indulgence (`LenientJSON`) et borné ; une session inconnue, une proposition sans effet ou déjà refusée sont écartées.

**Il lit, il ne fait rien d'autre.** Le prompt et ses consignes lui interdisent de taper dans une autre session, de poster sur un ticket ou une PR, de committer. Il n'a pas de méthode d'API en plus : ce qu'il change passe par son rapport, que Loom applique avec les mêmes appels que le sidebar (`renameSession`, `fileWorkspace`, `createWorkspaceSection`).

**Ce qu'il range est une proposition** (comme l'ADR-0020), sauf si l'utilisateur coche « Rename and file sessions automatically » : les propositions s'appliquent alors dès le rapport lu, et le bloc garde un journal des changements. Une proposition refusée n'est plus proposée ; « Forget them » dans les Réglages l'oublie.

**Le prompt est éditable** dans les Réglages, avec `{{brief}}`, `{{report}}` et `{{auto}}` ; le prompt par défaut n'est pas stocké, pour qu'une amélioration arrive à qui ne l'a pas touché.

**Ce qui nous attend remonte.** Le bloc SUPERVISOR en tête du sidebar des sessions montre les sessions qui nous attendent ou dont la réponse est arrivée, puis celles qui attendent un tiers, puis les propositions (Apply, Dismiss, Apply all) et les derniers changements. Une notification part quand une session passe à `needs_you` ou `unblocked`.

## Conséquences

- Chaque passage coûte un tour de claude avec le brief en entrée ; l'intervalle va de 5 à 240 minutes (15 par défaut). La conversation du superviseur grandit d'un passage à l'autre : claude la compacte.
- Loom doit être ouvert ; un passage manqué pendant la veille part au réveil (horloge continue, comme les reviews planifiées).
- Pour des passages sans surveillance, l'utilisateur autorise dans ses réglages Claude Code les outils en lecture qu'il utilise et l'écriture du rapport.
- Le déplacement d'une session d'un workspace à un autre n'est pas couvert ici : le superviseur range des workspaces entiers dans des sections.
