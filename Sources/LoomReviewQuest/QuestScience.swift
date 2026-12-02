import Foundation

// The capsules "Why it works": the facts bank of the review-quest skill
// (references/science.md), the only source of their text. A quest cites a
// capsule by id; an id not here fails validation.
public enum QuestScience {
    public static let capsules: [String: QuestCapsule] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static let all: [QuestCapsule] = [
        QuestCapsule(id: "vigilance", title: "Pourquoi des manches courtes et une pause",
                     fact: "Quand on surveille longtemps un flux pour y repérer des signaux rares, la détection baisse au fil de la tâche. Mackworth l'a montré avec une tâche simulant le travail des opérateurs radar.",
                     source: "Mackworth, 1948"),
        QuestCapsule(id: "erreur-prediction", title: "Pourquoi on te fait parier avant de montrer",
                     fact: "Les neurones à dopamine réagissent surtout à l'écart entre ce qu'on attendait et ce qui arrive : le signal d'erreur de prédiction. Sans pari préalable, pas d'écart à mesurer.",
                     source: "Schultz, Dayan & Montague, 1997"),
        QuestCapsule(id: "generation", title: "Pourquoi prédire avant de lire",
                     fact: "Une réponse qu'on produit soi-même se retient mieux qu'une réponse qu'on se contente de lire. C'est l'effet de génération.",
                     source: "Slamecka & Graf, 1978"),
        QuestCapsule(id: "hypercorrection", title: "Pourquoi on te demande ta confiance",
                     fact: "Une erreur commise avec beaucoup d'assurance est mieux corrigée ensuite qu'une erreur faite au hasard. C'est l'effet d'hypercorrection.",
                     source: "Butterfield & Metcalfe, 2001"),
        QuestCapsule(id: "pic-fin", title: "Pourquoi soigner la fin",
                     fact: "Le souvenir global d'une expérience dépend surtout de son moment le plus intense et de sa fin, bien plus que de sa durée.",
                     source: "Kahneman, Fredrickson, Schreiber & Redelmeier, 1993"),
        QuestCapsule(id: "effet-test", title: "Pourquoi une question avant l'explication",
                     fact: "Se tester sur une information la fait mieux retenir que la relire. C'est l'effet de test.",
                     source: "Roediger & Karpicke, 2006"),
        QuestCapsule(id: "curiosite", title: "Pourquoi une accroche avant le code",
                     fact: "Un état de curiosité active le circuit de la récompense et améliore la mémorisation, y compris d'informations croisées en chemin.",
                     source: "Gruber, Gelman & Ranganath, 2014"),
        QuestCapsule(id: "ecart-information", title: "Pourquoi l'accroche laisse un manque",
                     fact: "La curiosité naît d'un écart perçu entre ce qu'on sait et ce qu'on voudrait savoir. Montrer qu'il manque quelque chose suffit à donner envie de chercher.",
                     source: "Loewenstein, 1994"),
        QuestCapsule(id: "memoire-travail", title: "Pourquoi si peu de code à la fois",
                     fact: "La mémoire de travail ne garde qu'environ quatre éléments à la fois. Au-delà, on relit sans retenir.",
                     source: "Cowan, 2001"),
        QuestCapsule(id: "retour-immediat", title: "Pourquoi la réponse tombe tout de suite",
                     fact: "Un retour précis et rapide sur la tâche fait partie des leviers d'apprentissage les plus efficaces.",
                     source: "Hattie & Timperley, 2007"),
        QuestCapsule(id: "flow", title: "Pourquoi un objectif par manche",
                     fact: "L'état de concentration profonde qu'on appelle flow apparaît plus facilement avec un objectif clair, un retour immédiat et un défi à la hauteur de ses compétences.",
                     source: "Csikszentmihalyi, 1990"),
        QuestCapsule(id: "gradient-objectif", title: "Pourquoi la barre de progression",
                     fact: "L'effort tend à augmenter à mesure qu'on se rapproche d'un objectif visible.",
                     source: "Kivetz, Urminsky & Zheng, 2006"),
        QuestCapsule(id: "surjustification", title: "Pourquoi les points ne comptent pas tes commentaires",
                     fact: "Des récompenses extérieures attendues et liées au simple fait de faire la tâche peuvent réduire l'intérêt qu'on y porte pour elle-même.",
                     source: "Deci, Koestner & Ryan, 1999"),
        QuestCapsule(id: "goodhart", title: "Pourquoi pas de classement",
                     fact: "Quand une mesure devient un objectif, elle cesse d'être une bonne mesure : un compteur de commentaires produirait surtout des commentaires.",
                     source: "Strathern, 1997, d'après Goodhart, 1975"),
        QuestCapsule(id: "taille-revue", title: "Pourquoi on découpe les grosses PR",
                     fact: "Dans une étude sur des revues de code chez Cisco, la détection de défauts chutait au-delà de 200 à 400 lignes par session et après environ une heure de revue.",
                     source: "Cohen, SmartBear, 2006"),
        QuestCapsule(id: "comprendre-avant", title: "Pourquoi commencer par la mission",
                     fact: "En revue de code moderne, la principale difficulté des relecteurs est de comprendre le changement, avant même de chercher des défauts.",
                     source: "Bacchelli & Bird, 2013"),
    ]
}
