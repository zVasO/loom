# Les quêtes de revue : la revue jouée, dans un onglet natif posé sur l'onglet PRs

La revue d'une PR est une tâche de vigilance : chercher des défauts rares dans beaucoup de code correct, et la vigilance baisse vite quand on lit sans but. Le skill `review-quest` de l'utilisateur en fait une partie (pari, manches sur le vrai diff avec une question chacune, retour immédiat, boss, verdict, commentaires prêts à poster), mais il produit une page HTML par PR, hors de Loom : pas de vue d'ensemble des PR, pas de reprise, pas de discussion avec qui a préparé la partie, et des commentaires à recopier à la main. Décision : un onglet **Quêtes**, natif, à côté de l'onglet PRs.

## Décision

**Un onglet à part, pas un mode de l'onglet PRs.** Le tableau des quêtes liste les PR à relire (la boîte « en attente de moi » et les listes des projets, lues dans le même catalogue que l'onglet PRs) avec l'état de leur partie. L'onglet PRs reste l'outil de lecture libre (Browse, Review) ; une PR passe de l'un à l'autre par « Jouer » et « Ouvrir dans PRs ». Un 3e mode de l'onglet PRs a été écarté : le jeu y serait une vue parmi d'autres, et le tableau des quêtes n'a ni les mêmes colonnes ni le même tri.

**La partie est écrite par la session de revue visible, et Loom la vérifie.** « Préparer » lance (ou rattache) la session de revue de la PR, celle du tiroir de l'onglet PRs, sur le même worktree en lecture seule et avec les mêmes gardes (ADR-0014). Loom installe une commande `/review-quest` dans le worktree, comme `/setup-pr-review`. La session suit la phase 1 du skill, puis rend la partie par l'outil MCP `loom_quest_submit` (un `quest.json` au format du skill). Loom la valide (`LoomReviewQuest`, portage Swift du validateur de `quest.py`) : fichiers, hunks, lignes affichées, réponses `line`, liens `#chemin:ligne`, critères, extraits lus avec `git show <head>:<chemin>`. Une erreur est rendue à la session dans la réponse de l'outil, qui corrige et resoumet ; seule une partie valide est jouable. Écarté : `claude -p` en arrière-plan, comme la visite guidée (ADR-0015) : plus discret, mais il faudrait une seconde session pour discuter d'un point, qui repartirait de zéro.

**Le code affiché vient toujours du diff ou du dépôt.** La partie ne contient que des références (fichier, hunk, plage, extrait) et du texte. Loom rend le code avec son pipeline de diff ; aucune ligne de code n'est lue dans le JSON.

**Discuter d'un point, c'est écrire à cette session.** « Discuter de ce point » (touche D) tape dans la session un message préfixé de son contexte : la quête, la manche, sa question, le fichier et les lignes affichées, la réponse et la confiance du relecteur si elles existent. Avant la réponse, le message demande un indice sans la solution, et l'indice coûte la moitié des points de la manche. Le tiroir montre la vue conversation de la session (ADR-0023).

**Rien ne part sur GitHub sans le relecteur.** Les commentaires du débrief deviennent des brouillons de revue (`ReviewDraft`, ceux de l'onglet PRs), et « Publier » envoie une seule revue avec le verdict du relecteur, par `GitHubService.submitReview`. La session n'a aucun outil pour publier.

**Les points récompensent les défauts trouvés.** Pondérés par la sévérité que la partie déclare, multipliés par une confiance juste, jamais par le volume de commentaires ni la vitesse ; pas de série quotidienne. Ils s'ajoutent à une saison mensuelle. Progression, réponses et points sont gardés dans un fichier JSON du dossier de support (`review-quests.json`, jetable : le perdre coûte des parties, jamais une revue publiée), liés au SHA de tête de la PR.

## Conséquences

- Le skill reste la source : la commande `/review-quest` installée par Loom en est dérivée, et le même `quest.json` produit la page HTML hors de Loom (`quest.py build`) ou la partie dans l'onglet. Le format gagne une version (`"format": 2`) ; Loom refuse une version qu'il ne connaît pas.
- Une PR qui reçoit des commits après la préparation passe « À rejouer » : la session est prévenue du nouveau head comme aujourd'hui, la progression ancienne reste consultable, et une nouvelle partie se prépare sur le nouveau head.
- La partie est du texte écrit par un agent qui a lu du contenu non fiable (la PR). Le rendu Markdown n'accepte que les liens `https://` et `#chemin:ligne`, sans HTML ; les textes sont bornés (titre 120 caractères, explication 2 000) ; une partie qui dépasse 12 manches ou 100 lignes par manche est refusée.
- `loom_quest_submit` n'est servi qu'aux sessions de revue (marquées au lancement, ADR-0014) et ne vaut que pour la PR de la session : une session ne peut pas écrire la partie d'une autre PR.
- Préparer coûte des tokens (une session par PR, quelques minutes). « Préparer tout » lance deux sessions à la fois au plus, avec une estimation avant.
- La visite guidée (`PRTour`) reste dans l'onglet PRs ; elle n'est pas fusionnée avec la partie.
- Révision (décembre 2026) : le tableau ne liste plus les PR à relire ni leurs stacks, et l'onglet n'interroge plus GitHub pour elles. Le relecteur colle l'URL d'une PR ou d'un stack GitHub (`github.com/o/r/stack/42`, lu par l'API `repos/{o}/{r}/stacks/{n}`) ; un stack prépare les quêtes de toutes ses PR, deux sessions à la fois.
