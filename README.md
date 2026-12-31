# system-bootstrap — amorçage d'un poste neuf

La forge privée n'est joignable qu'à travers le tunnel **Pangolin**, et
l'installation du poste vit sur la forge : sans Pangolin pas de git, sans git pas de
Pangolin. Ce repo **public** casse la boucle : il pose le strict nécessaire pour
atteindre la forge, puis passe la main au repo `home`.

Aucun secret ni adresse ici : les identifiants du tunnel, l'adresse de la forge et sa clé SSH
viennent de **Proton Pass**.

## Utilisation

Sur un poste Linux (Ubuntu, Pop!_OS) fraîchement installé — `curl` n'est pas livré avec les
Ubuntu récents, d'où son installation en tête :

```sh
sudo apt-get update && sudo apt-get install -y curl && bash <(curl -fsSL https://raw.githubusercontent.com/n0ss1g3n/system-bootstrap/main/bootstrap.sh)
```

Sur un Mac, `curl` est déjà là :

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/n0ss1g3n/system-bootstrap/main/bootstrap.sh)
```

Le script reste compatible avec le bash 3.2 livré par macOS.

Ajouter `-y` (ou `--yes`) à la fin de la commande pour que l'installation complète ne pose
aucune question et retienne les choix par défaut, ou ceux de la dernière installation.

## Ce que fait le script

| # | étape | détail |
|---|-------|--------|
| 1 | prérequis | Sous Linux, `apt update` et `apt upgrade` sans confirmation, puis `git`, `curl`, `ssh`, `jq` via apt ; sous macOS, outils en ligne de commande d'Xcode. Puis `gum` (listes de choix), binaire officiel à empreinte vérifiée, dans `~/.local/bin` |
| 2 | Proton Pass | CLI via l'[installateur officiel](https://protonpass.github.io/pass-cli/get-started/installation/), puis `pass-cli login` ; sous Linux, session gardée dans le trousseau du bureau pour survivre au redémarrage |
| 3 | Pangolin | CLI via l'[installateur officiel](https://docs.pangolin.net/manage/clients/platforms/cli) |
| 4 | tunnel | si Pangolin n'est pas encore authentifié, affiche ses identifiants lus dans Proton Pass puis `pangolin login` ; dans tous les cas `pangolin up`, puis attend que la forge réponde |
| 5 | clé SSH | lance l'agent SSH de Proton Pass et le déclare pour la forge dans `~/.ssh/config` |
| 6 | relais | clone le repo `home` depuis la forge (ou le met à jour) et lance son `install.sh`, qui propose une liste à cocher des éléments propres à la plateforme (Linux ou macOS) |

Chaque étape est sautée si elle est déjà faite : le script se relance sans risque après
une interruption.

## Étapes manuelles

- **Connexion Proton Pass** : `pass-cli login` affiche un lien à ouvrir dans un
  navigateur.
- **Connexion Pangolin** : le navigateur n'a pas encore l'extension Proton Pass, donc
  le script lit l'élément Pangolin dans le coffre et affiche son URL, son identifiant
  et son mot de passe, à recopier dans `pangolin login`. Il le cherche sous le titre
  « Pangolin » dans le coffre `Personal` ; s'il n'y est pas, le coffre se choisit dans une liste
  et le script demande le titre.

## Adresse de la forge

Elle n'est pas dans ce repo : le script la lit dans la note `system-bootstrap` du coffre
`Personal`, dont le contenu est l'adresse de clonage du repo `home`
(`ssh://utilisateur@hôte:port/groupe/home.git`).

## Clé SSH

Rien à créer : la clé de la forge est un élément « Clé SSH » de Proton Pass, servie par
son agent sur `~/.ssh/proton-pass-agent.sock`. Le script n'utilise cet agent que pour
la forge (`IdentityAgent` dans `~/.ssh/config`).

L'agent lancé ici ne survit pas à un redémarrage, et la session Proton Pass non plus
(trousseau du noyau) : le rendre permanent relève de l'installation complète.
