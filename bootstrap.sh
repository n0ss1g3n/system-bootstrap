#!/usr/bin/env bash
set -euo pipefail

# Amorçage d'un poste neuf : la forge privée n'est joignable qu'à travers le
# tunnel Pangolin, et le reste de l'installation vit sur la forge. Ce script, lui, est
# public : il pose le strict nécessaire pour atteindre la forge, puis passe la main au
# repo `home` qui installe tout le reste.
#
# Aucun secret ni adresse ici : tout vient de Proton Pass, y compris l'adresse de la forge
# et sa clé SSH.

# Note de Proton Pass dont le contenu est l'adresse de clonage du repo `home`, de la forme
# ssh://utilisateur@hôte:port/groupe/home.git
FORGE_VAULT="Personal"
FORGE_ITEM="system-bootstrap"
# Élément de connexion du tunnel, cherché dans le même coffre
PANGOLIN_ITEM="Pangolin"
SYSTEM_DIR="$HOME/Space/System"
PASS_AGENT_SOCK="$HOME/.ssh/proton-pass-agent.sock"
GUM_VERSION="2.0.2"
SSH_CONFIG="$HOME/.ssh/config"

# Là où les installateurs posent leurs binaires. Tant que la session n'a pas été rouverte,
# ces dossiers manquent au PATH : à la relance, le script croirait tout absent et
# réinstallerait par-dessus un pass-cli en cours d'utilisation (« text file busy »).
PATH="$HOME/.local/bin:$HOME/.nix-profile/bin:/usr/local/bin:$PATH"

log() { echo; echo "==> $*"; }

# Lancé par `curl … | bash`, l'entrée standard est le script lui-même : les étapes
# interactives lisent donc explicitement le terminal.
pause() {
  read -r -p "$1 [Entrée pour continuer] " _ </dev/tty
}

# 1. git, curl, ssh et jq (requis par l'installateur de Proton Pass).
install_prerequisites() {
  case "$(uname -s)" in
    Linux) install_prerequisites_linux ;;
    Darwin) install_prerequisites_macos ;;
    *)
      echo "Plateforme non gérée : $(uname -s)" >&2
      exit 1
      ;;
  esac
}

# Aucune question : ni confirmation d'apt, ni choix sur un fichier de configuration modifié
# (on garde celui en place), ni demande de redémarrage de services.
upgrade_system_linux() {
  log "Mise à jour du système (apt update, apt upgrade)"
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get upgrade -y \
    -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold
}

install_prerequisites_linux() {
  upgrade_system_linux

  local missing=()
  command -v git >/dev/null 2>&1 || missing+=(git)
  command -v curl >/dev/null 2>&1 || missing+=(curl)
  command -v ssh >/dev/null 2>&1 || missing+=(openssh-client)
  command -v jq >/dev/null 2>&1 || missing+=(jq)

  if [ "${#missing[@]}" -eq 0 ]; then
    log "Prérequis déjà présents (git, curl, ssh, jq)"
    return
  fi

  log "Installation des prérequis : ${missing[*]}"
  sudo apt-get install -y "${missing[@]}"
}

# Sous macOS, curl, ssh et jq sont livrés avec le système ; git vient des outils en ligne
# de commande d'Xcode, dont l'installation passe par une fenêtre système.
install_prerequisites_macos() {
  if xcode-select -p >/dev/null 2>&1; then
    log "Outils en ligne de commande d'Xcode déjà présents"
  else
    log "Installation des outils en ligne de commande d'Xcode"
    xcode-select --install
    pause "Installation terminée ?"
  fi

  if ! command -v jq >/dev/null 2>&1; then
    echo "jq est introuvable : il est livré avec macOS à partir de la version 15." >&2
    exit 1
  fi
}

# Empreinte SHA-256 de l'archive gum de la version épinglée, par plateforme.
gum_checksum() {
  case "$1" in
    Linux_x86_64) echo d842e06d93dbed90af48cb8dd10698db6f22e331fc40346bb37bbc753109edc2 ;;
    Linux_arm64) echo 8ebf8b54ec1e8c81f2bb58b59ff9b70998186a4d11375f0cf357b80e0ccfa1d5 ;;
    Darwin_arm64) echo 4777a69b1170b8db23c95d5889fb32186cfda1a3ac950d339aa17e3513633890 ;;
    Darwin_x86_64) echo 5374966c7c7199ea879fcaa525ddc6d447a098d3d35496e430a9a1ef38d30485 ;;
  esac
}

# gum, pour les listes de choix. Nix n'est pas encore là à ce stade : on prend le binaire
# publié par Charm, version épinglée et empreinte vérifiée.
install_gum() {
  if command -v gum >/dev/null 2>&1; then
    log "gum déjà présent, installation sautée"
    return
  fi

  local arch platform archive expected actual tmp
  arch="$(uname -m)"
  if [ "$arch" = "aarch64" ]; then
    arch="arm64"
  fi
  platform="$(uname -s)_$arch"
  expected="$(gum_checksum "$platform")"
  if [ -z "$expected" ]; then
    echo "gum n'est pas prévu pour cette plateforme ($platform)." >&2
    exit 1
  fi

  log "Installation de gum $GUM_VERSION"
  archive="gum_${GUM_VERSION}_$platform"
  tmp="$(mktemp -d)"
  curl -fsSL -o "$tmp/gum.tar.gz" "https://github.com/charmbracelet/gum/releases/download/v$GUM_VERSION/$archive.tar.gz"

  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$tmp/gum.tar.gz" | cut -d' ' -f1)"
  else
    actual="$(shasum -a 256 "$tmp/gum.tar.gz" | cut -d' ' -f1)"
  fi
  if [ "$actual" != "$expected" ]; then
    echo "Empreinte de gum inattendue ($actual) : installation abandonnée." >&2
    exit 1
  fi

  tar -xzf "$tmp/gum.tar.gz" -C "$tmp"
  mkdir -p "$HOME/.local/bin"
  install -m 0755 "$tmp/$archive/gum" "$HOME/.local/bin/gum"
  rm -rf "$tmp"
  hash -r
}

# 2. Proton Pass (CLI), via l'installateur officiel. Il passe avant Pangolin : c'est le
#    coffre qui détient les identifiants du tunnel et la clé SSH de la forge.
install_proton_pass() {
  if command -v pass-cli >/dev/null 2>&1; then
    log "Proton Pass déjà présent, installation sautée"
    return
  fi

  log "Installation du CLI Proton Pass"
  curl -fsSL https://proton.me/download/pass-cli/install.sh | bash
  hash -r

  if ! command -v pass-cli >/dev/null 2>&1; then
    echo "Proton Pass est installé mais introuvable dans le PATH : ouvre un nouveau terminal et relance ce script." >&2
    exit 1
  fi
}

# Sous Linux, pass-cli range par défaut la clé de sa session dans le trousseau du noyau, vidé
# à chaque redémarrage : il faudrait se reconnecter à chaque fois. On la confie au trousseau du
# bureau (Secret Service) quand il existe, pour ce script et pour les sessions suivantes.
keep_proton_pass_session() {
  local env_file="$HOME/.config/environment.d/proton-pass.conf"

  if [ "$(uname -s)" != "Linux" ]; then
    return
  fi
  if ! busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus \
    ListActivatableNames 2>/dev/null | grep -q org.freedesktop.secrets; then
    echo "    Pas de trousseau de bureau : la connexion à Proton Pass sera à refaire après un redémarrage."
    return
  fi

  export PROTON_PASS_LINUX_KEYRING=dbus
  if [ ! -e "$env_file" ]; then
    mkdir -p "$(dirname "$env_file")"
    echo "PROTON_PASS_LINUX_KEYRING=dbus" >"$env_file"
  fi
}

login_proton_pass() {
  if pass-cli info >/dev/null 2>&1; then
    log "Proton Pass : session déjà ouverte"
    return
  fi

  log "Connexion à Proton Pass (ouvre le lien affiché dans un navigateur)"
  until pass-cli info >/dev/null 2>&1; do
    pass-cli login </dev/tty || true
  done
}

# L'adresse de la forge n'est pas écrite dans ce script public : on la lit dans Proton Pass.
load_forge_address() {
  HOME_REPO_URL="$(pass-cli item view --vault-name "$FORGE_VAULT" --item-title "$FORGE_ITEM" --field note 2>/dev/null || true)"

  case "$HOME_REPO_URL" in
    ssh://*@*:*/*) ;;
    *)
      echo "Adresse de la forge introuvable : la note « $FORGE_ITEM » du coffre « $FORGE_VAULT » doit contenir ssh://utilisateur@hôte:port/groupe/home.git" >&2
      exit 1
      ;;
  esac

  local authority="${HOME_REPO_URL#ssh://}"
  authority="${authority%%/*}"
  FORGE_USER="${authority%%@*}"
  FORGE_HOST="${authority#*@}"
  FORGE_PORT="${FORGE_HOST##*:}"
  FORGE_HOST="${FORGE_HOST%%:*}"
}

# 3. CLI Pangolin, via l'installateur officiel (détecte l'architecture, dernière version).
install_pangolin() {
  if command -v pangolin >/dev/null 2>&1; then
    log "Pangolin déjà présent, installation sautée"
    return
  fi

  log "Installation du CLI Pangolin"
  curl -fsSL https://static.pangolin.net/get-cli.sh | bash
  hash -r

  if ! command -v pangolin >/dev/null 2>&1; then
    echo "Pangolin est installé mais introuvable dans le PATH : ouvre un nouveau terminal et relance ce script." >&2
    exit 1
  fi
}

# ssh-keyscan sort toujours en succès : c'est la clé d'hôte reçue qui prouve que la forge
# répond.
forge_reachable() {
  [ -n "$(ssh-keyscan -T 3 -p "$FORGE_PORT" "$FORGE_HOST" 2>/dev/null)" ]
}

# Affiche les champs de connexion d'un élément de Proton Pass. Échoue si aucun n'est lu.
print_pass_login() {
  local vault="$1" title="$2" field value found=1

  for field in url username email password; do
    value="$(pass-cli item view --vault-name "$vault" --item-title "$title" --field "$field" 2>/dev/null || true)"
    if [ -n "$value" ]; then
      echo "    $field : $value"
      found=0
    fi
  done

  return "$found"
}

# Sur un poste neuf le navigateur n'a pas encore l'extension Proton Pass : on lit les
# identifiants du tunnel dans le coffre et on les affiche, à recopier dans `pangolin login`.
# Le coffre et le titre sont demandés plutôt qu'écrits ici, ce repo étant public.
show_pangolin_credentials() {
  local vaults=() vault title

  log "Identifiants Pangolin (lus dans Proton Pass)"
  if print_pass_login "$FORGE_VAULT" "$PANGOLIN_ITEM"; then
    return
  fi

  # Pas à l'emplacement convenu : on demande où il se trouve
  echo "Élément « $PANGOLIN_ITEM » introuvable dans le coffre « $FORGE_VAULT »."
  while IFS= read -r vault; do
    vaults+=("$vault")
  done < <(pass-cli vault list --output json | jq -r '.. | objects | .name? // empty')

  while true; do
    if ! vault="$(gum choose --header "Coffre contenant l'élément Pangolin :" "${vaults[@]}" </dev/tty)"; then
      echo "Choix du coffre annulé." >&2
      exit 1
    fi
    read -r -p "Titre de l'élément [$PANGOLIN_ITEM] : " title </dev/tty
    if [ -z "$title" ]; then
      title="$PANGOLIN_ITEM"
    fi

    echo
    if print_pass_login "$vault" "$title"; then
      return
    fi

    echo "Élément « $title » introuvable dans le coffre « $vault ». Éléments de ce coffre :"
    pass-cli item list --vault-name "$vault" --filter-type login || true
  done
}

# 4. Connexion au tunnel. La forge n'est joignable qu'à travers lui : qu'elle réponde est
#    donc le signe que le tunnel est monté.
connect_pangolin() {
  if forge_reachable; then
    log "Tunnel déjà monté ($FORGE_HOST répond)"
    return
  fi

  # Déjà authentifié (relance du script, tunnel simplement arrêté) : pas de nouvelle connexion
  # par le navigateur, il suffit de remonter le tunnel.
  if pangolin auth status </dev/null >/dev/null 2>&1; then
    log "Pangolin déjà authentifié, montage du tunnel"
  else
    show_pangolin_credentials

    log "Connexion à Pangolin (serveur et identifiants affichés ci-dessus)"
    pangolin login </dev/tty
  fi
  pangolin up </dev/tty

  local attempt
  for attempt in $(seq 1 30); do
    if forge_reachable; then
      return
    fi
    sleep 1
  done

  echo "Le tunnel est lancé mais $FORGE_HOST ne répond toujours pas (voir \`pangolin status\` et \`pangolin logs\`)." >&2
  exit 1
}

pass_agent_has_keys() {
  SSH_AUTH_SOCK="$PASS_AGENT_SOCK" ssh-add -l >/dev/null 2>&1
}

# 5. Clé SSH de la forge : rien à créer, elle vit dans Proton Pass. Son agent la sert
#    sur un socket dédié, que ssh n'utilise que pour la forge.
setup_ssh_agent() {
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"

  if pass_agent_has_keys; then
    log "Agent SSH Proton Pass déjà lancé"
  else
    log "Lancement de l'agent SSH Proton Pass"
    pass-cli ssh-agent daemon start --socket-path "$PASS_AGENT_SOCK"

    local attempt
    for attempt in $(seq 1 15); do
      if pass_agent_has_keys; then
        break
      fi
      sleep 1
    done
  fi

  if ! pass_agent_has_keys; then
    echo "L'agent Proton Pass ne sert aucune clé : vérifie que la clé de la forge est bien un élément « Clé SSH » dans Pass." >&2
    exit 1
  fi

  if grep -qs "$FORGE_HOST" "$SSH_CONFIG"; then
    return
  fi

  log "Déclaration de l'agent Proton Pass dans $SSH_CONFIG"
  cat >>"$SSH_CONFIG" <<EOF

# Forge : clé servie par l'agent SSH de Proton Pass
Host $FORGE_HOST
    IdentityAgent $PASS_AGENT_SOCK
EOF
  chmod 600 "$SSH_CONFIG"
}

# La forge répond « Welcome to GitLab » puis ferme la session : code de sortie non nul
# même quand l'authentification réussit, d'où le test sur le message.
forge_accepts_key() {
  ssh -T -p "$FORGE_PORT" -o StrictHostKeyChecking=accept-new "$FORGE_USER@$FORGE_HOST" </dev/null 2>&1 | grep -q "Welcome"
}

check_forge_access() {
  log "Vérification de l'accès à la forge"
  until forge_accepts_key; do
    echo "La forge refuse les clés de Proton Pass. Clés servies par l'agent, à déclarer dans les réglages SSH de ton compte sur la forge :"
    echo
    SSH_AUTH_SOCK="$PASS_AGENT_SOCK" ssh-add -L
    echo
    pause "Réessayer ?"
  done
}

# 6. Passage de relais : `home` propose les repos de la plateforme, installe Nix puis
#    les repos choisis.
run_home_install() {
  local home_repo="$SYSTEM_DIR/home"

  if [ -d "$home_repo/.git" ]; then
    # En avance rapide uniquement : si home a divergé, on lance ce qui est sur le disque.
    log "Mise à jour de home ($home_repo)"
    if ! git -C "$home_repo" pull --ff-only --quiet; then
      echo "    Mise à jour impossible, on garde la version sur le disque."
    fi
  else
    log "Clonage de home dans $home_repo"
    mkdir -p "$SYSTEM_DIR"
    git clone "$HOME_REPO_URL" "$home_repo"
  fi

  log "Lancement de l'installation complète (home/install.sh)"
  cd "$home_repo"
  # Les options reçues (-y, --yes) sont transmises telles quelles
  exec ./install.sh "$@" </dev/tty
}

install_prerequisites
install_gum
install_proton_pass
keep_proton_pass_session
login_proton_pass
load_forge_address
install_pangolin
connect_pangolin
setup_ssh_agent
check_forge_access
run_home_install "$@"
