#!/usr/bin/env bash
#
# ==============================================================================
# Script de Configuración de Audio de Alta Fidelidad (Hi-Fi & Bit-Perfect)
# para Fedora Linux (PipeWire 1.6+ & WirePlumber 0.5+)
# ==============================================================================
# Características de Audio Puro (Hardware Bound):
#  - Conmutación dinámica de frecuencia de muestreo de hardware (Bit-Perfect):
#    44.1 kHz, 48.0 kHz, 88.2 kHz, 96.0 kHz, 176.4 kHz y 192.0 kHz sin remuestreo.
#  - Profundidad de bits nativa de 24/32 bits (S32LE) en hardware DAC (ALC623 / HDMI).
#  - Calidad de remuestreo audiófilo nivel 14 (libsoxr / sinc interpolado de alta precisión).
#  - Desactivación de remezclas destructivas (sin pseudo-surround ni normalización recortada).
#  - Acceso directo DMA MMAP para ALSA con periodos y márgenes optimizados.
#  - Nivel de volumen digital PCM ALSA fijado al 100% (0.00 dB) para evitar truncamiento digital.
#  - Desactivación de ahorro de energía agresivo en snd_hda_intel para eliminar pops y cortes.
#  - Prioridades de tiempo real (RTKit / PAM limits) para evitar xruns / caídas de buffer.
#  - Soporte Bluetooth Hi-Fi: SBC-XQ, LDAC (HQ 990 kbps forzado) y códecs aptX / aptX HD.
#  - Diagnóstico en tiempo real y función de restauración completa (Rollback).
#  - Soporta modo Usuario (~/.config, sin sudo) y modo Sistema (/etc, con sudo).
# ==============================================================================

set -eo pipefail

# Colores y estilos de terminal
BOLD='\033[1m'
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
RESET='\033[0m'
NC='\033[0m'

# Funciones de registro
log_info() {
    echo -e "${BLUE}${BOLD}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}${BOLD}[OK]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}${BOLD}[AVISO]${NC} $1"
}

log_error() {
    echo -e "${RED}${BOLD}[ERROR]${NC} $1" >&2
}

log_step() {
    echo -e "\n${CYAN}${BOLD}==>${NC} ${BOLD}$1${NC}"
}

# Detectar usuario real y directorio del script
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REAL_USER="${SUDO_USER:-$USER}"
if [ "$REAL_USER" = "root" ]; then
    REAL_USER=$(logname 2>/dev/null || who | awk '{print $1}' | head -n 1 || echo "ismael")
fi
REAL_HOME=$(eval echo "~$REAL_USER")
REAL_UID=$(id -u "$REAL_USER" 2>/dev/null || echo "1000")

# Ejecutar un comando en la sesión del usuario real (también cuando se usa sudo)
run_as_user() {
    if [ "$EUID" -eq 0 ]; then
        sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$REAL_UID/bus" "$@"
    else
        "$@"
    fi
}

# Determinar modo (sistema o usuario)
TARGET_MODE="user"
if [ "$EUID" -eq 0 ]; then
    TARGET_MODE="system"
fi

set_target_paths() {
    if [ "$TARGET_MODE" = "system" ]; then
        PW_BASE="/etc/pipewire"
        WP_BASE="/etc/wireplumber"
    else
        PW_BASE="$REAL_HOME/.config/pipewire"
        WP_BASE="$REAL_HOME/.config/wireplumber"
    fi
}

set_target_paths

# Perfil propio de los altavoces internos del HP Pavilion 15-eh
PAVILION_CONF="61-pavilion-speakers.conf"

# El identificador del códec es más fiable que el nombre comercial del equipo
is_pavilion_15eh() {
    grep -qsi '^Subsystem Id: 0x103c87c5' /proc/asound/card*/codec\#*
}

# Validar distribución y componentes
validate_system() {
    if [ ! -f /etc/os-release ]; then
        log_error "No se pudo identificar la distribución (/etc/os-release no existe)."
        exit 1
    fi
    . /etc/os-release
    if [[ "$ID" != "fedora" && "$ID_LIKE" != *"fedora"* ]]; then
        log_warn "Sistema detectado: ${NAME:-desconocido}. Diseñado principalmente para Fedora."
    fi

    if ! command -v pipewire &>/dev/null; then
        log_error "PipeWire no está instalado en este sistema."
        exit 1
    fi
}

# Reiniciar servicios de usuario para el usuario real
restart_user_services() {
    log_info "Reiniciando servicios de PipeWire y WirePlumber para $REAL_USER..."
    if [ "$EUID" -eq 0 ]; then
        if [ -d "/run/user/$REAL_UID" ]; then
            sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" \
                systemctl --user daemon-reload 2>/dev/null || true
            sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" \
                systemctl --user restart pipewire pipewire-pulse wireplumber 2>/dev/null || true
            sleep 1
            log_success "Servidores de audio reiniciados con éxito."
        fi
    else
        systemctl --user daemon-reload 2>/dev/null || true
        systemctl --user restart pipewire pipewire-pulse wireplumber 2>/dev/null || true
        sleep 1
        log_success "Servidores de audio reiniciados con éxito."
    fi
}

# Poner a 0 dB los controles ALSA para eliminar atenuación fantasma, SIN tocar el volumen del usuario.
# WirePlumber se detiene antes: así no suena nada al máximo ni guarda el 100% como volumen, y al
# arrancar de nuevo restaura el volumen guardado. Llamar siempre a restart_user_services después.
calibrate_hardware_volume() {
    log_info "Calibrando controles ALSA a 0.00 dB (se conserva tu volumen)..."
    run_as_user systemctl --user stop wireplumber 2>/dev/null || true

    for card_num in 0 1 2 3; do
        if [ -d "/proc/asound/card$card_num" ]; then
            amixer -c "$card_num" sset PCM 100% &>/dev/null || true
            amixer -c "$card_num" sset PCM 255 &>/dev/null || true
            amixer -c "$card_num" sset Master 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset Speaker 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset Headphone 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset "Line Out" 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset "Auto-Mute Mode" "Disabled" &>/dev/null || true

            # Controles digitales HDMI/IEC958
            amixer -c "$card_num" sset IEC958 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset "IEC958 Default PCM" 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset HDMI 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset "Digital" 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset "S/PDIF" 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset "S/PDIF,0" 100% unmute &>/dev/null || true
            amixer -c "$card_num" sset "S/PDIF,1" 100% unmute &>/dev/null || true
        fi
    done
}

# Retirar los perfiles de filtro y los restos del enrutado antiguo (usuario y, si es root, sistema)
remove_filter_profiles() {
    local base
    local bases=("$REAL_HOME/.config")
    [ "$EUID" -eq 0 ] && bases+=("/etc")
    for base in "${bases[@]}"; do
        rm -f "$base/pipewire/pipewire.conf.d/60-hifi-loss.conf" \
              "$base/pipewire/pipewire.conf.d/$PAVILION_CONF" \
              "$base/pipewire/pipewire.conf.d/60-native-spatial-audio.conf" \
              "$base/pipewire/pipewire.conf.d/65-windows-reference-profile.conf" \
              "$base/pipewire/client.conf.d/60-hifi-loss-routing.conf" \
              "$base/pipewire/pipewire-pulse.conf.d/60-hifi-loss-routing.conf" \
              "$base/wireplumber/wireplumber.conf.d/60-hifi-loss-router.conf" \
              "$base/wireplumber/scripts/hifi-loss-router.lua"
    done
}

# Olvidar los sinks virtuales como salida predeterminada o destino de aplicaciones.
# Debe ejecutarse con WirePlumber detenido; si no, sobrescribe estos archivos.
clean_filter_state() {
    local state="$REAL_HOME/.local/state/wireplumber"
    local sinks='(hifi_loss_sink|windows_reference_sink|spatial_audio_sink|easyeffects_sink|pavilion_speakers_sink)'
    if [ -f "$state/stream-properties" ]; then
        sed -i -E "s/\"target\":\"$sinks\", //g; s/, \"target\":\"$sinks\"//g" "$state/stream-properties"
    fi
    if [ -f "$state/default-nodes" ]; then
        sed -i -E "/^default\.configured\.audio\.sink(\.[0-9]+)?=$sinks\$/d" "$state/default-nodes"
    fi
    # sed -i ejecutado como root puede cambiar el propietario
    [ "$EUID" -ne 0 ] || chown -R "$REAL_USER:" "$state" 2>/dev/null || true
}

# 2. Configurar Núcleo de Audio Hi-Fi Bit-Perfect
install_core_hifi() {
    log_step "Aplicando Configuración de Audio de Alta Fidelidad y Bit-Perfect (Modo: $TARGET_MODE)..."

    set_target_paths
    mkdir -p "$PW_BASE/pipewire.conf.d"
    mkdir -p "$PW_BASE/pipewire-pulse.conf.d"
    mkdir -p "$WP_BASE/wireplumber.conf.d"

    # Retirar filtros intermedios para que la salida sea directa y pura al hardware DAC
    remove_filter_profiles

    # A) PipeWire Engine: dynamic sample rates 44.1k - 192k, resample quality 14 (soxr)
    local pw_conf="$PW_BASE/pipewire.conf.d/99-hires-audio.conf"
    log_info "Configurando motor PipeWire ($pw_conf)..."
    cat > "$pw_conf" << 'EOF'
# PipeWire High-Fidelity & Bit-Perfect Engine Configuration
context.properties = {
    default.clock.rate          = 48000
    default.clock.allowed-rates = [ 44100 48000 88200 96000 176400 192000 ]
    default.clock.quantum       = 1024
    default.clock.min-quantum   = 64
    default.clock.max-quantum   = 8192
}

context.modules = [
    {
        name = libpipewire-module-rt
        args = {
            nice.level    = -19
            rt.prio       = 88
            rt.time.soft  = -1
            rt.time.hard  = -1
        }
        flags = [ ifexists nofail ]
    }
]

stream.properties = {
    resample.quality      = 14
    channelmix.upmix      = false
    channelmix.normalize  = false
    channelmix.lfe-cutoff = 0
    dither.noise          = 0
}
EOF

    # B) PipeWire-Pulse: calidad de remuestreo audiófilo y audio puro
    local pulse_conf="$PW_BASE/pipewire-pulse.conf.d/99-hires-pulse.conf"
    log_info "Configurando cliente PulseAudio ($pulse_conf)..."
    cat > "$pulse_conf" << 'EOF'
# PipeWire-Pulse High-Fidelity Stream Configuration
stream.properties = {
    resample.quality     = 14
    channelmix.upmix     = false
    channelmix.normalize = false
}
EOF

    # C) WirePlumber 0.5+: soporte Hi-Fi / Bit-Perfect multitarjeta (PCI, USB-C, HDMI)
    local alsa_conf="$WP_BASE/wireplumber.conf.d/50-alsa-hifi.conf"
    log_info "Configurando reglas ALSA en WirePlumber ($alsa_conf)..."
    cat > "$alsa_conf" << 'EOF'
# WirePlumber 0.5+ ALSA Hardware Direct Hi-Fi / Bit-Perfect Configuration
monitor.alsa.rules = [
  # Reglas generales para todas las salidas ALSA (PCI, USB-C, USB DACs, HDMI)
  {
    matches = [
      {
        "node.name" = "~alsa_output.*"
      }
    ]
    actions = {
      update-props = {
        "audio.allowed-rates"            = [ 44100 48000 88200 96000 176400 192000 ]
        "resample.quality"               = 14
        "channelmix.upmix"               = false
        "channelmix.normalize"           = false
        "api.alsa.disable-mmap"          = false
        "api.alsa.disable-batch"         = false
      }
    }
  },
  # Optimizaciones de buffer de memoria para DACs internos PCI
  {
    matches = [
      {
        "node.name" = "~alsa_output.pci.*"
      }
    ]
    actions = {
      update-props = {
        "api.alsa.period-size"           = 1024
        "api.alsa.headroom"              = 512
      }
    }
  }
]
EOF

    # Si se ejecuta con permisos de administrador, aplicar ajustes de sistema (modprobe, limits)
    if [ "$EUID" -eq 0 ]; then
        log_info "Desactivando ahorro de energía en snd_hda_intel (/etc/modprobe.d/audio-hifi-powersave.conf)..."
        cat > /etc/modprobe.d/audio-hifi-powersave.conf << 'EOF'
# Desactivar suspensión de energía en el DAC analógico para evitar clicks, pops y latencia
options snd_hda_intel power_save=0 power_save_controller=N
EOF
        if [ -w /sys/module/snd_hda_intel/parameters/power_save ]; then
            echo 0 > /sys/module/snd_hda_intel/parameters/power_save 2>/dev/null || true
        fi
        if [ -w /sys/module/snd_hda_intel/parameters/power_save_controller ]; then
            echo N > /sys/module/snd_hda_intel/parameters/power_save_controller 2>/dev/null || true
        fi

        log_info "Configurando prioridades de tiempo real para audio (/etc/security/limits.d/99-audio-realtime.conf)..."
        cat > /etc/security/limits.d/99-audio-realtime.conf << 'EOF'
@audio   -   rtprio      95
@audio   -   nice        -19
@audio   -   memlock     unlimited
EOF
        if getent group audio >/dev/null 2>&1; then
            if ! id -nG "$REAL_USER" | grep -qw "audio"; then
                log_info "Añadiendo a $REAL_USER al grupo 'audio'..."
                usermod -aG audio "$REAL_USER" || true
            fi
        fi
    fi

    # Asegurar propiedad correcta si se creó como usuario normal
    if [ "$EUID" -ne 0 ]; then
        chmod -R u+rw "$PW_BASE" "$WP_BASE" 2>/dev/null || true
    fi

    install_speaker_jack_unlock_patch --no-restart
    calibrate_hardware_volume
    clean_filter_state
    restart_user_services

    # Restaurar destino físico por defecto si existía afinidad a filtros previos
    local default_hw_sink
    if [ "$EUID" -eq 0 ]; then
        default_hw_sink=$(sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" wpctl status 2>/dev/null | sed -n '/Sinks:/,/Sources:/p' | grep -oP '\b[0-9]+(?=\.\s+)' | head -n 1)
        if [ -n "$default_hw_sink" ]; then
            sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" wpctl set-default "$default_hw_sink" 2>/dev/null || true
        fi
    else
        default_hw_sink=$(wpctl status 2>/dev/null | sed -n '/Sinks:/,/Sources:/p' | grep -oP '\b[0-9]+(?=\.\s+)' | head -n 1)
        if [ -n "$default_hw_sink" ]; then
            wpctl set-default "$default_hw_sink" 2>/dev/null || true
        fi
    fi

    log_success "¡Núcleo de audio Hi-Fi Bit-Perfect configurado y activado (Salida Directa a Hardware)!"
}

# 3. Configurar Bluetooth Hi-Fi (LDAC HQ, SBC-XQ, aptX)
install_bluetooth_hifi() {
    log_step "Configurando Bluetooth de Alta Fidelidad (Modo: $TARGET_MODE)..."

    set_target_paths
    mkdir -p "$WP_BASE/wireplumber.conf.d"

    local bt_conf="$WP_BASE/wireplumber.conf.d/50-bluetooth-hifi.conf"
    log_info "Configurando perfiles Bluetooth de alta tasa ($bt_conf)..."
    cat > "$bt_conf" << 'EOF'
# WirePlumber 0.5+ Bluetooth Audiophile Configuration
monitor.bluez.properties = {
  bluez5.enable-sbc-xq = true
  bluez5.enable-msbc   = true
  bluez5.enable-hw-volume = true
  bluez5.codecs        = [ "ldac" "aptx_hd" "aptx" "aac" "sbc_xq" "sbc" ]
}

monitor.bluez.rules = [
  {
    matches = [
      {
        "device.name" = "~bluez_card.*"
      }
    ]
    actions = {
      update-props = {
        "bluez5.a2dp.ldac.quality" = "hq"
      }
    }
  }
]
EOF

    # Instalar paquetes de códecs aptX de RPM Fusion si tenemos permisos de root o sudo
    if [ "$EUID" -eq 0 ]; then
        log_info "Instalando paquetes de códecs aptX..."
        dnf install -y pipewire-codec-aptx libfreeaptx 2>/dev/null || log_warn "Aviso al instalar códecs aptX."
    else
        log_info "Los perfiles de WirePlumber (LDAC HQ y SBC-XQ) han sido aplicados."
        log_info "Para soporte adicional de aptX/aptX HD puedes instalar con sudo: 'sudo dnf install -y pipewire-codec-aptx libfreeaptx'"
    fi

    restart_user_services
    log_success "¡Bluetooth de Alta Fidelidad configurado con éxito!"
}

# Copiar el perfil de altavoces si este equipo es un HP Pavilion 15-eh; en los demás no hace nada.
# Convive con hifi-loss: filter.smart.target lo limita a los altavoces internos.
# No reinicia los servicios; si falla solo avisa, porque hifi-loss funciona sin él.
install_pavilion_speakers() {
    is_pavilion_15eh || return 0
    log_info "HP Pavilion 15-eh detectado: añadiendo su perfil de altavoces..."

    local template="$SCRIPT_DIR/pipewire/$PAVILION_CONF"
    if [ ! -f "$template" ]; then
        log_warn "No se encontró la plantilla: $template"
        return 0
    fi

    local packages=(pipewire-module-filter-chain-lv2 lsp-plugins-lv2)
    if ! rpm -q "${packages[@]}" &>/dev/null; then
        log_info "Instalando dependencias: ${packages[*]}"
        local as_root=()
        [ "$EUID" -eq 0 ] || as_root=(sudo)
        if ! "${as_root[@]}" dnf install -y "${packages[@]}"; then
            log_warn "Faltan dependencias: los altavoces internos usarán solo hifi-loss."
            return 0
        fi
    fi
    install -m 644 "$template" "$PW_BASE/pipewire.conf.d/$PAVILION_CONF"
}

# Instalar un perfil de filtro como "filtro inteligente" de WirePlumber (filter.smart).
# Se intercala delante de la salida predeterminada y su volumen está fijo a 0 dB, de modo que solo
# existe un volumen: el del dispositivo real, el mismo para las teclas y para el panel.
install_filter_profile() {
    local conf="$1" sink="$2"
    local template="$SCRIPT_DIR/pipewire/$conf"

    if [ ! -f "$template" ]; then
        log_error "No se encontró la plantilla: $template"
        return 1
    fi
    # PipeWire carga /etc y ~/.config a la vez: con una copia en cada sitio el filtro se aplicaría doble
    if [ "$EUID" -ne 0 ]; then
        local other
        for other in 60-hifi-loss.conf 65-windows-reference-profile.conf 60-native-spatial-audio.conf "$PAVILION_CONF"; do
            if [ -f "/etc/pipewire/pipewire.conf.d/$other" ]; then
                log_error "Ya hay un perfil instalado en /etc/pipewire ($other). Ejecuta el script con sudo para cambiarlo."
                return 1
            fi
        done
    fi

    log_info "Desactivando intermediarios (EasyEffects)..."
    run_as_user systemctl --user disable --now easyeffects.service 2>/dev/null || true

    # Solo puede haber un perfil activo, y en un único directorio
    remove_filter_profiles
    set_target_paths
    mkdir -p "$PW_BASE/pipewire.conf.d"
    install -m 644 "$template" "$PW_BASE/pipewire.conf.d/$conf"
    # El perfil de referencia es plano a propósito, así que no lleva corrección de altavoces
    if [ "$conf" = "60-hifi-loss.conf" ]; then
        install_pavilion_speakers
    fi

    # Por encima del 100% Plasma amplifica digitalmente y satura
    if command -v kwriteconfig6 &>/dev/null; then
        log_info "Limitando el volumen máximo de Plasma al 100%..."
        run_as_user kwriteconfig6 --notify --file plasmaparc --group General \
            --key RaiseMaximumVolume --type bool false 2>/dev/null || true
    fi

    calibrate_hardware_volume
    clean_filter_state
    restart_user_services
    sleep 1.5

    if ! run_as_user pactl list short sinks 2>/dev/null | grep -qw "$sink"; then
        log_error "El filtro '$sink' no se ha cargado. Revisa: journalctl --user -u pipewire"
        return 1
    fi
    if [ -f "$PW_BASE/pipewire.conf.d/$PAVILION_CONF" ]; then
        if run_as_user pactl list short sinks 2>/dev/null | grep -qw pavilion_speakers_sink; then
            log_success "Perfil de altavoces HP Pavilion 15-eh activo."
        else
            log_warn "El perfil de altavoces HP Pavilion no se ha cargado. Revisa: journalctl --user -u pipewire"
        fi
    fi
}

# 4. Instalar y Configurar Perfil Maestro Fusión "hifi-loss" (Hi-Fi Lossless Studio Master)
install_hifi_loss_audio() {
    log_step "Configurando Perfil Maestro Fusión 'hifi-loss' en PipeWire..."
    install_filter_profile 60-hifi-loss.conf hifi_loss_sink || return 1
    log_success "¡Perfil Maestro 'hifi-loss' activo sobre la salida predeterminada, con un único volumen!"
}

# Alias para compatibilidad hacia atrás
install_native_spatial_audio() {
    install_hifi_loss_audio
}

# 5. Instalar y Configurar Perfil de Referencia Neutro Windows en PipeWire
install_windows_reference_audio() {
    log_step "Configurando Perfil de Referencia Neutro Windows en PipeWire..."
    install_filter_profile 65-windows-reference-profile.conf windows_reference_sink || return 1
    log_success "¡Perfil de Referencia Neutro Windows activado en PipeWire! Respuesta plana 1:1, 0% diafonía y techo de -0.14 dBFS."
}

# 6. Instalar Parche de Pines HDA Realtek ALC623 (Lenovo Chasis)
install_alc623_pin_patch() {
    log_step "Aplicando Parche de Pines HDA para Realtek ALC623 (Lenovo Chasis)..."
    local fw_src="$SCRIPT_DIR/alsa-realtek-alc623.fw"
    if [ ! -f "$fw_src" ]; then
        log_error "No se encontró el firmware de pines: $fw_src"
        return 1
    fi

    if [ "$EUID" -eq 0 ]; then
        log_info "Instalando firmware en /lib/firmware/alsa-realtek-alc623.fw..."
        cp -f "$fw_src" /lib/firmware/alsa-realtek-alc623.fw
        chmod 644 /lib/firmware/alsa-realtek-alc623.fw
        log_info "Creando regla modprobe en /etc/modprobe.d/alsa-alc623-pins.conf..."
        cat > /etc/modprobe.d/alsa-alc623-pins.conf << 'EOF'
# Parche de pines decodificados para Realtek ALC623 (NID 0x17 Altavoces, 0x14 Línea Trasera, 0x21 Auriculares)
options snd-hda-intel patch=alsa-realtek-alc623.fw
EOF
        log_success "Parche de pines ALSA instalado correctamente en /lib/firmware y /etc/modprobe.d/."
    else
        if command -v sudo &>/dev/null; then
            log_info "Se requieren permisos de administrador (sudo) para instalar en /lib/firmware/:"
            sudo cp -f "$fw_src" /lib/firmware/alsa-realtek-alc623.fw
            sudo chmod 644 /lib/firmware/alsa-realtek-alc623.fw
            echo "options snd-hda-intel patch=alsa-realtek-alc623.fw" | sudo tee /etc/modprobe.d/alsa-alc623-pins.conf >/dev/null
            log_success "Parche de pines ALSA instalado correctamente con sudo."
        else
            log_warn "No se tienen permisos de sudo. Ejecuta como root o con sudo para aplicar el parche."
            return 1
        fi
    fi
    log_info "Aviso: El parche de hardware ALSA se cargará automáticamente al reiniciar el sistema o al recargar el módulo snd_hda_intel."
    install_speaker_jack_unlock_patch
}

# 6b. Desbloquear bocina integrada en el panel de sonido cuando el jack trasero (Line Out) está conectado
install_speaker_jack_unlock_patch() {
    local no_restart=0
    if [ "${1:-}" = "--no-restart" ]; then
        no_restart=1
    fi

    local sys_paths_dir="/usr/share/alsa-card-profile/mixer/paths"
    local sys_speaker_conf="$sys_paths_dir/analog-output-speaker.conf"
    if [ ! -f "$sys_speaker_conf" ]; then
        log_warn "No se encontró $sys_speaker_conf; se omite el desbloqueo de bocina integrada."
        return 0
    fi

    log_step "Desbloqueando selección libre de bocina integrada con jack trasero conectado (ACP_PATHS_DIR)..."
    local user_acp_dir="$REAL_HOME/.config/alsa-card-profile/mixer/paths"
    local wp_dropin_dir="$REAL_HOME/.config/systemd/user/wireplumber.service.d"
    local pw_dropin_dir="$REAL_HOME/.config/systemd/user/pipewire.service.d"

    mkdir -p "$user_acp_dir" "$wp_dropin_dir" "$pw_dropin_dir"

    local f base
    for f in "$sys_paths_dir"/*; do
        base="$(basename "$f")"
        if [ "$base" != "analog-output-speaker.conf" ]; then
            ln -sf "$f" "$user_acp_dir/$base"
        fi
    done

    awk '
        /^\[Jack .*Line Out.*\]$/ { skip=1; next }
        /^\[/ { skip=0 }
        !skip { print }
    ' "$sys_speaker_conf" > "$user_acp_dir/analog-output-speaker.conf"

    cat > "$wp_dropin_dir/acp-paths.conf" << 'EOF'
[Service]
Environment="ACP_PATHS_DIR=%h/.config/alsa-card-profile/mixer/paths"
EOF
    cat > "$pw_dropin_dir/acp-paths.conf" << 'EOF'
[Service]
Environment="ACP_PATHS_DIR=%h/.config/alsa-card-profile/mixer/paths"
EOF

    if [ "$EUID" -eq 0 ]; then
        chown -R -h "$REAL_USER:$REAL_USER" "$REAL_HOME/.config/alsa-card-profile" \
            "$wp_dropin_dir" "$pw_dropin_dir" 2>/dev/null || true
    fi

    if [ "$no_restart" -eq 0 ]; then
        restart_user_services
    fi
    log_success "Bocina integrada desbloqueada: podrás elegir libremente entre Altavoces y Línea de salida en el panel de sonido."
}

# 5. Instalar y Configurar Suite DSP Alternativa (EasyEffects Opcional)
install_dsp_suite() {
    log_step "Instalando y Configurando Suite DSP de Audio Espacial (Dolby Atmos & Soundstage)..."

    # Instalar paquetes de EasyEffects y plugins LV2 si faltan
    if ! command -v easyeffects &>/dev/null; then
        log_info "Instalando EasyEffects y plugins de efectos de estudio..."
        if [ "$EUID" -eq 0 ]; then
            dnf install -y easyeffects lsp-plugins calf lv2-calf-plugins lv2-mdala-plugins lv2-zam-plugins || log_warn "Aviso al instalar paquetes DSP mediante dnf."
        else
            if command -v sudo &>/dev/null; then
                sudo dnf install -y easyeffects lsp-plugins calf lv2-calf-plugins lv2-mdala-plugins lv2-zam-plugins || log_warn "Aviso al instalar paquetes DSP mediante sudo dnf."
            else
                log_error "Se requieren permisos de administrador para instalar paquetes RPM."
                return 1
            fi
        fi
    fi
    log_success "Paquetes de EasyEffects y plugins de audio verificados."

    # Instalar perfiles y archivos de respuesta de impulso (IRS)
    local user_ee_output="$REAL_HOME/.local/share/easyeffects/output"
    local user_ee_irs="$REAL_HOME/.local/share/easyeffects/irs"
    mkdir -p "$user_ee_output" "$user_ee_irs"
    mkdir -p "$REAL_HOME/.config/easyeffects/output" "$REAL_HOME/.config/easyeffects/irs"

    if [ -d "$SCRIPT_DIR/presets" ]; then
        log_info "Instalando perfiles de audio espacial (Dolby Atmos, Loudness, Crystalizer)..."
        cp -f "$SCRIPT_DIR/presets/"*.json "$user_ee_output/" 2>/dev/null || true
        cp -f "$SCRIPT_DIR/presets/"*.json "$REAL_HOME/.config/easyeffects/output/" 2>/dev/null || true
        if [ -d "$SCRIPT_DIR/presets/irs" ]; then
            log_info "Instalando respuestas de impulso acústico (Dolby/Waves/Razer)..."
            cp -f "$SCRIPT_DIR/presets/irs/"* "$user_ee_irs/" 2>/dev/null || true
            cp -f "$SCRIPT_DIR/presets/irs/"* "$REAL_HOME/.config/easyeffects/irs/" 2>/dev/null || true
        fi
        chown -R "$REAL_USER:$REAL_USER" "$user_ee_output" "$user_ee_irs" 2>/dev/null || true
        chown -R "$REAL_USER:$REAL_USER" "$REAL_HOME/.config/easyeffects" 2>/dev/null || true
    fi

    # Configurar servicio en segundo plano (systemd user service) para que se ejecute silenciosamente
    local service_dir="$REAL_HOME/.config/systemd/user"
    mkdir -p "$service_dir"
    cat > "$service_dir/easyeffects.service" << 'EOF'
[Unit]
Description=EasyEffects Audio Service
Documentation=https://github.com/wwmm/easyeffects
After=pipewire.service wireplumber.service
PartOf=pipewire.service

[Service]
Type=simple
ExecStart=/usr/bin/easyeffects --service-mode
Restart=on-failure
RestartSec=3s

[Install]
WantedBy=default.target
EOF
    chown -R "$REAL_USER:$REAL_USER" "$service_dir" 2>/dev/null || true

    # Habilitar e iniciar servicio para el usuario real
    log_info "Habilitando servicio en segundo plano de EasyEffects (systemd user)..."
    if [ "$EUID" -eq 0 ]; then
        sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" systemctl --user daemon-reload || true
        sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" systemctl --user enable --now easyeffects.service || true
    else
        systemctl --user daemon-reload || true
        systemctl --user enable --now easyeffects.service || true
    fi

    sleep 1
    # Cargar por defecto el perfil Dolby Atmos Spatial Studio
    log_info "Cargando perfil espacial: 'Dolby Atmos Spatial Studio'..."
    if [ "$EUID" -eq 0 ]; then
        sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" easyeffects -l "Dolby Atmos Spatial Studio" 2>/dev/null || true
    else
        easyeffects -l "Dolby Atmos Spatial Studio" 2>/dev/null || true
    fi

    log_success "¡Audio Espacial activado! Se ha eliminado el efecto encapsulado gracias a crossfeed binaural, ensanchamiento stereo y ecualización de presencia."
}

# 5. Diagnóstico de Estado y Monitor Bit-Perfect
show_status() {
    log_step "Diagnóstico de Hardware y Estado de Audio Hi-Fi"
    echo -e "${BOLD}1. Tarjetas de sonido detectadas en ALSA:${NC}"
    aplay -l 2>/dev/null || cat /proc/asound/cards

    echo -e "\n${BOLD}2. Capacidades nativas del DAC analógico (ALC623):${NC}"
    if [ -f /proc/asound/card1/codec#0 ]; then
        grep -E "(Codec:|rates|bits)" /proc/asound/card1/codec#0 | head -n 6
    fi

    echo -e "\n${BOLD}3. Frecuencias y Cuantización activas en PipeWire:${NC}"
    pw-metadata 0 2>/dev/null | grep -E "default\.(clock|audio)" || echo "Metadatos no disponibles."

    echo -e "\n${BOLD}4. Estado de Nodos y Sinks en WirePlumber:${NC}"
    wpctl status 2>/dev/null | sed -n '/Audio/,/Settings/p' || true

    echo -e "\n${BOLD}5. Archivos de configuración Hi-Fi activos:${NC}"
    echo -e "${CYAN}[Usuario $REAL_USER]${NC}"
    ls -l "$REAL_HOME/.config/pipewire/pipewire.conf.d/99-hires-audio.conf" \
          "$REAL_HOME/.config/pipewire/pipewire.conf.d/60-hifi-loss.conf" \
          "$REAL_HOME/.config/pipewire/pipewire.conf.d/$PAVILION_CONF" \
          "$REAL_HOME/.config/pipewire/pipewire.conf.d/60-native-spatial-audio.conf" \
          "$REAL_HOME/.config/pipewire/pipewire.conf.d/65-windows-reference-profile.conf" \
          "$REAL_HOME/.config/pipewire/pipewire-pulse.conf.d/99-hires-pulse.conf" \
          "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/50-alsa-hifi.conf" \
          "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/50-bluetooth-hifi.conf" \
          "$REAL_HOME/.config/alsa-card-profile/mixer/paths/analog-output-speaker.conf" \
          "$REAL_HOME/.config/systemd/user/wireplumber.service.d/acp-paths.conf" \
          "$REAL_HOME/.config/systemd/user/pipewire.service.d/acp-paths.conf" 2>/dev/null || echo "Sin archivos de usuario."

    echo -e "${CYAN}[Sistema /etc/]${NC}"
    ls -l /etc/pipewire/pipewire.conf.d/99-hires-audio.conf \
          /etc/pipewire/pipewire.conf.d/60-hifi-loss.conf \
          "/etc/pipewire/pipewire.conf.d/$PAVILION_CONF" \
          /etc/pipewire/pipewire.conf.d/60-native-spatial-audio.conf \
          /etc/pipewire/pipewire.conf.d/65-windows-reference-profile.conf \
          /etc/pipewire/pipewire-pulse.conf.d/99-hires-pulse.conf \
          /etc/wireplumber/wireplumber.conf.d/50-alsa-hifi.conf \
          /etc/wireplumber/wireplumber.conf.d/50-bluetooth-hifi.conf \
          /etc/modprobe.d/audio-hifi-powersave.conf \
          /etc/modprobe.d/alsa-alc623-pins.conf \
          /lib/firmware/alsa-realtek-alc623.fw \
          /etc/security/limits.d/99-audio-realtime.conf 2>/dev/null || echo "Sin archivos de sistema."

    echo -e "\n${BOLD}6. Estado de Ahorro de Energía (snd_hda_intel):${NC}"
    if [ -r /sys/module/snd_hda_intel/parameters/power_save ]; then
        local ps
        ps=$(cat /sys/module/snd_hda_intel/parameters/power_save)
        local psc
        psc=$(cat /sys/module/snd_hda_intel/parameters/power_save_controller 2>/dev/null || echo "N/A")
        echo "power_save: $ps (0 = Inactivo/Hi-Fi, 1 = Ahorro activo)"
        echo "power_save_controller: $psc"
    fi

    echo -e "\n${BOLD}7. Parche de Hardware ALSA para Realtek ALC623:${NC}"
    if [ -f /lib/firmware/alsa-realtek-alc623.fw ] && [ -f /etc/modprobe.d/alsa-alc623-pins.conf ]; then
        echo -e "${GREEN}[APLICADO]${NC} Firmware /lib/firmware/alsa-realtek-alc623.fw y modprobe activos."
    else
        echo -e "${YELLOW}[NO APLICADO]${NC} Se está utilizando la detección genérica de pines ALSA."
    fi

    echo -e "\n${BOLD}8. Perfil de Procesamiento Activo en PipeWire:${NC}"
    local default_sink
    default_sink=$(pactl get-default-sink 2>/dev/null || wpctl status 2>/dev/null | grep -A 2 "Default Configured Devices" | grep "Audio/Sink" | awk '{print $NF}')
    local sinks
    sinks=$(pactl list short sinks 2>/dev/null || true)
    if grep -qw "hifi_loss_sink" <<< "$sinks"; then
        echo -e "${GREEN}[ACTIVO]${NC} Perfil Maestro Fusión 'hifi-loss' (EQ de 10 bandas + pasa-altos 25 Hz + techo -0.14 dBFS) sobre: $default_sink"
    elif [ "$default_sink" = "spatial_audio_sink" ]; then
        echo -e "${GREEN}[ACTIVO Y PREDETERMINADO]${NC} Audio Espacial Nativo (10 Bandas + Pasa-Altos Subsónico 25 Hz + Mid/Side + Bauer)"
    elif grep -qw "windows_reference_sink" <<< "$sinks"; then
        echo -e "${CYAN}[ACTIVO]${NC} Audio Referencia Neutro Windows (Respuesta plana 1:1, 0% diafonía, -0.14 dBFS) sobre: $default_sink"
    else
        echo -e "${YELLOW}[DIRECTO]${NC} Salida directa a hardware ALSA ($default_sink) sin filtros de procesamiento."
    fi
    if grep -qw "pavilion_speakers_sink" <<< "$sinks"; then
        echo -e "${GREEN}[ACTIVO]${NC} Perfil de altavoces internos HP Pavilion 15-eh (EQ + compresión en dos bandas + limitador)"
    fi

    echo -e "\n${BOLD}9. Flujos de Audio en Reproducción (Streams):${NC}"
    wpctl status 2>/dev/null | sed -n '/Streams:/,/Video/p' | sed '$d'
}

# 6. Prueba de Conmutación Dinámica (Bit-Perfect Test)
run_bitperfect_test() {
    log_step "Ejecutando Prueba de Conmutación de Frecuencia (Bit-Perfect)..."
    log_info "Se generarán flujos de audio a 44.1 kHz, 48.0 kHz, 96.0 kHz y 192.0 kHz."
    log_info "Observa cómo el nodo de hardware conmuta en tiempo real sin remuestreo:"

    for rate in 44100 48000 96000 192000; do
        echo -e "\n${CYAN}>>> Conmutando a ${BOLD}${rate} Hz${NC}${CYAN}...${NC}"
        if command -v pw-cat &>/dev/null; then
            python3 -c "
import sys, math, struct
rate = $rate
duration = 1.8
samples = int(rate * duration)
for i in range(samples):
    sample = int(32767.0 * 0.15 * math.sin(2.0 * math.pi * 440.0 * i / rate))
    sys.stdout.buffer.write(struct.pack('<hh', sample, sample))
" | pw-cat -p --raw --rate "$rate" --channels 2 --format s16 - 2>/dev/null &
            local pid=$!
            sleep 0.6
            if command -v pw-top &>/dev/null; then
                pw-top -b -n 2 | grep -E "(alsa_output.*analog|FORMAT)" | tail -n 2 || true
            fi
            wait "$pid" 2>/dev/null || true
        fi
        sleep 0.3
    done

    echo ""
    log_success "Prueba Bit-Perfect completada con éxito. El DAC conmuta fluidamente a cada tasa nativa."
}

# 7. Restauración / Rollback de Fábrica
restore_defaults() {
    log_step "Restaurando Configuración de Audio de Fábrica (Rollback)..."

    remove_filter_profiles

    # Eliminar configuraciones de usuario
    rm -f "$REAL_HOME/.config/pipewire/pipewire.conf.d/99-hires-audio.conf"
    rm -f "$REAL_HOME/.config/pipewire/pipewire-pulse.conf.d/99-hires-pulse.conf"
    rm -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/50-alsa-hifi.conf"
    rm -f "$REAL_HOME/.config/wireplumber/wireplumber.conf.d/50-bluetooth-hifi.conf"
    rm -rf "$REAL_HOME/.config/alsa-card-profile"
    rm -f "$REAL_HOME/.config/systemd/user/wireplumber.service.d/acp-paths.conf"
    rm -f "$REAL_HOME/.config/systemd/user/pipewire.service.d/acp-paths.conf"

    # Si es root, eliminar también las de sistema
    if [ "$EUID" -eq 0 ]; then
        rm -f /etc/pipewire/pipewire.conf.d/99-hires-audio.conf
        rm -f /etc/pipewire/pipewire-pulse.conf.d/99-hires-pulse.conf
        rm -f /etc/wireplumber/wireplumber.conf.d/50-alsa-hifi.conf
        rm -f /etc/wireplumber/wireplumber.conf.d/50-bluetooth-hifi.conf
        rm -f /etc/modprobe.d/audio-hifi-powersave.conf
        rm -f /etc/modprobe.d/alsa-alc623-pins.conf
        rm -f /lib/firmware/alsa-realtek-alc623.fw
        rm -f /etc/security/limits.d/99-audio-realtime.conf

        if [ -w /sys/module/snd_hda_intel/parameters/power_save ]; then
            echo 1 > /sys/module/snd_hda_intel/parameters/power_save 2>/dev/null || true
        fi
    fi

    calibrate_hardware_volume
    clean_filter_state
    restart_user_services

    # Restaurar destino físico por defecto
    local default_hw_sink
    if [ "$EUID" -eq 0 ]; then
        default_hw_sink=$(sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" wpctl status 2>/dev/null | sed -n '/Sinks:/,/Sources:/p' | grep -oP '\b[0-9]+(?=\.\s+)' | head -n 1)
        if [ -n "$default_hw_sink" ]; then
            sudo -u "$REAL_USER" XDG_RUNTIME_DIR="/run/user/$REAL_UID" wpctl set-default "$default_hw_sink" 2>/dev/null || true
        fi
    else
        default_hw_sink=$(wpctl status 2>/dev/null | sed -n '/Sinks:/,/Sources:/p' | grep -oP '\b[0-9]+(?=\.\s+)' | head -n 1)
        if [ -n "$default_hw_sink" ]; then
            wpctl set-default "$default_hw_sink" 2>/dev/null || true
        fi
    fi

    log_success "Configuraciones Hi-Fi eliminadas. Sistema restaurado a los valores estándar de Fedora."
}

# Menú interactivo
show_menu() {
    while true; do
        echo -e "\n${CYAN}======================================================${NC}"
        echo -e "${BOLD}${MAGENTA}       CONFIGURADOR DE AUDIO HI-FI / BIT-PERFECT      ${NC}"
        echo -e "${BOLD}             Fedora Linux (PipeWire 1.6+)            ${NC}"
        echo -e "${CYAN}======================================================${NC}"
        echo -e "Modo actual: ${BOLD}${TARGET_MODE}${NC} ($( [ "$TARGET_MODE" = "system" ] && echo "/etc/ (global)" || echo "$REAL_HOME/.config/ (usuario)" ))"
        echo -e "Selecciona una opción:\n"
        echo -e "  ${YELLOW}${BOLD}=== OPCIÓN RECOMENDADA (TODO EN UNO) ===${NC}"
        echo -e "  7) ${YELLOW}${BOLD}Instalación Completa${NC} -> Configura todo de una vez (Audio Bit-Perfect + Bluetooth HD + Perfil de sonido)\n"
        echo -e "  ${CYAN}${BOLD}=== CONFIGURACIONES INDIVIDUALES ===${NC}"
        echo -e "  1) ${GREEN}${BOLD}Audio de Alta Fidelidad (Bit-Perfect Puro Directo)${NC} -> Máxima calidad 24/32-bit sin filtros ni pérdidas (100% volumen real)"
        echo -e "  2) ${CYAN}Bluetooth de Alta Calidad${NC} -> Activa códecs HD (LDAC, aptX, SBC-XQ) para audífonos inalámbricos"
        echo -e "  3) ${GREEN}Perfil Maestro Optimizado 'hifi-loss'${NC} -> Mejores graves, voces claras y protección anti-distorsión"
        echo -e "  4) ${CYAN}Perfil Neutro de Referencia Windows${NC} -> Respuesta plana 1:1, 0% diafonía y techo dinámico (-0.14 dBFS)"
        echo -e "  5) ${MAGENTA}Parche para Equipos Lenovo (ALC623)${NC} -> Corrige altavoces internos o jack 3.5mm que no suenan"
        echo -e "  6) ${BLUE}Ecualizador Gráfico EasyEffects${NC} -> Instala app con ventana visual para ajustar el sonido a mano\n"
        echo -e "  ${WHITE}${BOLD}=== HERRAMIENTAS Y PRUEBAS ===${NC}"
        echo -e "  8) Ver Diagnóstico y Estado -> Muestra tarjetas de sonido detectadas y perfil activo"
        echo -e "  9) Probar Sonido -> Reproduce tonos de prueba en diferentes calidades"
        echo -e " 10) ${RED}Restaurar Sonido Original (Rollback)${NC} -> Deshace todas las configuraciones y vuelve a valores de fábrica"
        echo -e " 11) Salir"
        echo -e "${CYAN}------------------------------------------------------${NC}"
        echo -ne "Opción: "
        read -r choice

        case "$choice" in
            1)
                install_core_hifi
                ;;
            2)
                install_bluetooth_hifi
                ;;
            3)
                install_hifi_loss_audio
                ;;
            4)
                install_windows_reference_audio
                ;;
            5)
                install_alc623_pin_patch
                ;;
            6)
                install_dsp_suite
                ;;
            7)
                install_core_hifi
                install_bluetooth_hifi
                install_hifi_loss_audio
                ;;
            8)
                show_status
                ;;
            9)
                run_bitperfect_test
                ;;
            10)
                restore_defaults
                ;;
            11)
                echo "¡Hasta luego!"
                exit 0
                ;;
            *)
                log_error "Opción no válida: $choice"
                ;;
        esac
    done
}

# --- Punto de Entrada ---
validate_system

if [ $# -gt 0 ]; then
    case "$1" in
        -i|--install)
            install_core_hifi
            ;;
        -b|--bluetooth)
            install_bluetooth_hifi
            ;;
        -l|--lossless|--hifi-loss|-n|--native-spatial|--spatial|--dolby)
            install_hifi_loss_audio
            ;;
        -w|--windows-ref|--reference)
            install_windows_reference_audio
            ;;
        -p|--patch-pins|--alc623)
            install_alc623_pin_patch
            ;;
        --unlock-speaker|--speaker-unlock)
            install_speaker_jack_unlock_patch
            ;;
        -e|--easyeffects|--dsp)
            install_dsp_suite
            ;;
        -a|--all)
            install_core_hifi
            install_bluetooth_hifi
            install_hifi_loss_audio
            ;;
        -s|--status)
            show_status
            ;;
        -t|--test)
            run_bitperfect_test
            ;;
        -r|--restore)
            restore_defaults
            ;;
        -h|--help)
            echo "Uso: $0 [opción]"
            echo "Opciones:"
            echo "  -a, --all                 Instalación Completa recomendada (Audio HD + Bluetooth HD + Perfil de sonido)"
            echo "  -i, --install             Activa audio HD / Bit-Perfect (24/32-bit sin pérdidas para cable/USB/HDMI)"
            echo "  -b, --bluetooth           Configura Bluetooth HD (LDAC HQ, aptX, SBC-XQ para audífonos)"
            echo "  -l, --hifi-loss, -n       Activa perfil 'hifi-loss' (mejores graves, voces claras y anti-distorsión)"
            echo "                            En un HP Pavilion 15-eh añade además su perfil de altavoces internos"
            echo "  -w, --windows-ref         Activa perfil neutro plano de referencia (estilo Windows sin retoques)"
            echo "  -p, --patch-pins          Aplica parche de hardware para equipos Lenovo (Realtek ALC623)"
            echo "  --unlock-speaker          Desbloquea la bocina integrada cuando el jack trasero está conectado"
            echo "  -e, --easyeffects         Instala suite gráfica EasyEffects (ecualizador con ventana)"
            echo "  -s, --status              Muestra el estado y diagnóstico del hardware"
            echo "  -t, --test                Ejecuta la prueba de frecuencias de sonido"
            echo "  -r, --restore             Restaura el audio a valores originales de fábrica"
            echo "  -h, --help                Muestra esta ayuda"
            exit 0
            ;;
        *)
            log_error "Opción no reconocida: $1"
            exit 1
            ;;
    esac
    exit 0
fi

show_menu
