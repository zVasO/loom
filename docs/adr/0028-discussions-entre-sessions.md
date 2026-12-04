# Les discussions entre sessions : un lien ouvert par l'utilisateur, des messages tapés par Loom

Quand plusieurs sessions claude travaillent sur des morceaux liés (l'app et le CLI, le front et l'API), l'utilisateur sert aujourd'hui de facteur : il recopie ce qu'une session a décidé dans le terminal d'une autre. Il veut les faire discuter directement. L'ADR-0010 avait exclu de l'API, délibérément, « envoyer du texte dans un terminal » : un agent manipulé par un fichier du dépôt pourrait alors en piloter un autre. Il prévoyait aussi qu'une extension de ce genre passerait par une confirmation dans l'app, jamais par un simple token.

## Décision

**C'est l'utilisateur qui ouvre la discussion, dans l'app.** Clic droit sur une session claude (sa carte workspace ou une de ses lignes) › « Talk With… » ouvre une fenêtre qui liste toutes les sessions claude comme la barre latérale les montre : par projet, chaque workspace avec son nom, ses badges et sa branche, puis ses sessions. L'utilisateur coche une ou plusieurs sessions en cours d'exécution et peut donner un sujet. Ce geste tient lieu de la confirmation demandée par l'ADR-0010 : une session ne peut écrire qu'aux sessions avec lesquelles l'utilisateur l'a liée (`SessionTalks`, LoomCore).

**Les agents écrivent par un outil explicite.** `talk.peers` (`loom_talk_peers`) liste les sessions avec qui on discute ; `talk.send` (`loom_talk_send`, `loom talk send <id|all> <texte>`) écrit à une session, à plusieurs ou à toutes. Ces outils sont listés pour toute session et pré-approuvés, puisque le lien vient de l'utilisateur. Ils ne répondent qu'au token de la session : le token global, lisible par n'importe quel shell de l'utilisateur, ne peut taper chez personne. Écarté : recopier automatiquement chaque fin de tour d'une session chez les autres. Ce serait plus bavard, le travail en cours de chaque session serait recopié, et l'agent ne choisirait pas ce qu'il dit. L'utilisateur a choisi l'outil explicite.

**Loom tape les messages au bon moment.** Un message attend dans la file de sa destinataire. Il est tapé, avec les autres messages en attente, quand la session est `idle` ou que son tour s'est fini sur une question. Il n'est jamais tapé pendant un tour, ni par-dessus une demande de permission : c'est la même règle que pour les étapes de workflow (ADR-0021). La file est abandonnée après 30 minutes, ou quand la session s'arrête. Le message arrive en tête : « [Loom] Message from “Titre” (session id) ». L'utilisateur le voit dans le terminal ou la vue conversation de la destinataire, comme tout ce qu'elle lit.

**Une discussion se met en pause.** Après 20 messages, `talk.send` répond `conflict` et l'agent est invité à dire à l'utilisateur où il en est. « Talks › Resume » redonne 20 messages, « End Talk » ferme la discussion, et chaque session en est prévenue. Deux agents ne tournent donc jamais en boucle sans que l'utilisateur le voie.

## Conséquences

- Les liens (`SessionTalks`) sont gardés d'un lancement à l'autre dans UserDefaults (`loom.talks`). Les messages en attente ne sont pas gardés : ils meurent avec l'app, comme les PTY (ADR-0006).
- Une session archivée quitte ses discussions ; une discussion qui ne garde qu'une session prend fin.
- Rouvrir une discussion entre les mêmes sessions ne crée pas de doublon : c'est la même discussion, avec un nouveau sujet et une nouvelle série de 20 messages.
- Une session arrêtée ne peut pas être choisie dans la fenêtre : il faut d'abord la reprendre.
- Les sessions lancées avant la mise à jour n'ont pas les outils `loom_talk_*` tant qu'elles ne sont pas relancées : `loom mcp` lit son catalogue au démarrage.
