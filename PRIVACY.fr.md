# Confidentialité

[English version](PRIVACY.md)

Fountain Studio est une application gratuite et open source qui fonctionne sur votre Mac. Nous n’avons aucun serveur. Nous ne
collectons rien : pas de compte chez nous, pas de statistiques d’usage, pas de télémétrie, pas de rapports de plantage, pas de
recherche de mises à jour. OpenAI et les autres fournisseurs cités ci-dessous ne parrainent ni n’approuvent l’application.

## Ce qui quitte votre Mac, et à quel moment

Du texte ne part que lorsque vous demandez quelque chose qui a besoin d’un fournisseur que vous avez choisi : une commande de
l’assistant, un test de connexion, une liste de modèles, ou une lecture à voix haute avec une voix en ligne ou celle d’un serveur.
Écrire, ouvrir, enregistrer et exporter n’envoient rien.

- Les commandes de l’assistant envoient au fournisseur choisi dans les réglages IA ce dont la commande a besoin : le texte
  sélectionné et sa scène, votre question, tout le scénario pour une analyse, des passages des scénarios de votre projet et, pour un
  projet, des parties de sa bible, de son brief, de ses faits acceptés et de ses cartes d’idées. « Ce que voit l’assistant » montre
  la part qui vient du projet.
- Le test de connexion envoie quelques mots écrits par l’application. Lister les modèles et vérifier une clé envoient votre clé ou
  votre connexion, pas votre scénario.
- La lecture à voix haute envoie au fournisseur choisi dans les réglages « Lecture à voix haute » les répliques en cours de
  lecture, avec au plus trois répliques d’avance, la voix choisie, le modèle, la langue et les indications de jeu. Afficher la liste
  des voix interroge aussi ce fournisseur ; écouter un extrait d’une voix lui envoie une ligne du scénario. Arrêter ou mettre en
  pause annule ce qui est en cours d’envoi. Les voix du Mac fonctionnent sur votre Mac et n’envoient rien.

## À qui

Uniquement au fournisseur que vous avez choisi, à son adresse : OpenAI, Anthropic, Google, Mistral, ElevenLabs, ou l’adresse que
vous avez saisie pour Ollama ou pour votre propre serveur (une adresse qui commence par http:// n’est pas chiffrée). L’usage qu’un
fournisseur fait de ce qu’il reçoit dépend de ses propres conditions et de sa politique de confidentialité.

« Obtenir une clé » et « Gérer l’utilisation » ouvrent une page web dans votre navigateur.

## Continuer avec ChatGPT

C’est facultatif. Cela permet à l’assistant d’utiliser votre forfait ChatGPT au lieu d’une clé d’API. L’application n’a pas accès à
vos conversations ChatGPT et ne vous demande jamais votre mot de passe ni vos cookies.

- Vous vous connectez sur la page d’OpenAI, dans votre navigateur. L’application envoie à OpenAI son nom et un identifiant
  aléatoire de cette installation, puis attend la réponse sur votre Mac uniquement (127.0.0.1), cinq minutes au plus.
- L’application reçoit l’identifiant de votre compte, votre adresse e-mail et des jetons qui lui permettent d’envoyer vos
  demandes. Elle demande ensuite à OpenAI les modèles dont dispose votre compte.
- Les demandes faites avec le forfait vont à l’API d’OpenAI avec la consigne de ne pas conserver la réponse. Les conditions et la
  politique de confidentialité d’OpenAI s’y appliquent.
- Un jeton n’est renouvelé que lorsqu’une de vos demandes en a besoin. La lecture à voix haute ne l’utilise jamais.
- Se déconnecter arrête les demandes, demande à OpenAI de révoquer la connexion et supprime les jetons de ce Mac, même quand OpenAI
  est injoignable ; l’application vous le dit alors. Si le Trousseau refuse de les supprimer, ils restent sur ce Mac et
  l’application le dit. Vous pouvez aussi retirer l’application dans les réglages de ChatGPT.

## Ce qui est conservé sur votre Mac, et comment l’effacer

- Clés d’API : dans le Trousseau macOS. Retirez-les dans les réglages IA. Si le Trousseau refuse une clé, elle reste en mémoire
  jusqu’à ce que vous quittiez l’application. Après une mise à jour depuis une version précédente, l’élément du Trousseau créé par
  cette version est gardé volontairement, pour qu’elle continue de fonctionner : il contient toujours votre clé, et retirer la clé
  dans les réglages IA ne le supprime pas (supprimez-le à la main, voir plus bas).
- Connexion ChatGPT : les jetons sont dans un seul élément du Trousseau, supprimé quand vous vous déconnectez. Après la
  déconnexion, un second élément garde l’identifiant de cette installation, l’identifiant client qu’OpenAI vous a attribué,
  l’identifiant de votre compte et votre adresse e-mail, pour que la connexion suivante les réutilise.
- Pour supprimer chaque élément à la main : ouvrez Trousseaux d’accès et supprimez les éléments nommés
  io.fountainstudio.assistant.
- Réglages (fournisseurs, adresses, modèles, choix ; aucune clé, aucun jeton) : dans les préférences de l’application,
  ~/Library/Preferences/com.exalandru.fountainstudio.plist.
- Audio conservé : les répliques déjà lues, dans ~/Library/Caches/com.exalandru.fountainstudio/ReadAloud (500 Mo au plus).
  Videz-le dans les réglages IA.
- Vos scénarios, et ce que l’assistant y a trouvé (remarques, faits, idées) : dans vos propres fichiers et les dossiers à côté.
  Supprimez-les comme n’importe quel fichier.
