# Tarzar

Tarzar (`tar` + `lanzar`) instala y registra aplicaciones distribuidas como
tarballs en GNU/Linux. Extrae en `/opt`, crea accesos `.desktop` y añade
lanzadores de terminal en `/usr/local/bin`.

![Menú actual de Tarzar](src/screenshot.png)

## Uso

```bash
chmod +x instalar-apps.sh
./instalar-apps.sh
```

El menú permite instalar o registrar Zen Browser, Antigravity IDE, VSCodium,
una aplicación tarball genérica o una carpeta ya presente en `/opt`.

También admite ejecución directa:

```bash
./instalar-apps.sh --zen          # Zen oficial desde tarball
./instalar-apps.sh --gentoo-tools # PCSX2 o Zen desde código fuente
./instalar-apps.sh --pcsx2
./instalar-apps.sh --zen-build
./instalar-apps.sh --virtualbox   # VirtualBox en Fedora (akmods y Secure Boot)
./instalar-apps.sh --audio-hifi   # Audio Hi-Fi / Bit-Perfect (192kHz/24bit, PipeWire)
./instalar-apps.sh --spatial      # Audio Espacial Nativo PipeWire (C/SPA, convolución HRIR, sin intermediarios)
./instalar-apps.sh --easyeffects  # Audio Espacial alternativo mediante EasyEffects (GUI dinámico)
./instalar-apps.sh --gamepad      # Parche mandos Bluetooth/XInput (Steam, Lutris, Proton)
./instalar-apps.sh --browser-mpris# Parche multimedia para navegadores (timeline y posición en KDE Plasma)
./instalar-apps.sh --debloat      # Desinstalar bloatware en Fedora (LibreOffice, Firefox, apps GNOME)
./instalar-apps.sh --hw-tuning    # Ajuste al hardware del host (VA-API, zram, energía, Btrfs, servicios)
./instalar-apps.sh --fedora-tools # Menú de herramientas para Fedora
```

## Herramientas Gentoo

- `gentoo-tools/pcsx2.sh` clona o actualiza PCSX2 en `~/Documentos/pcsx2`,
  lo compila y crea lanzadores solo para el usuario.
- `gentoo-tools/zen-browser.sh` clona Zen Browser en el directorio XDG de
  Descargas, lo compila con `--disable-necko-wifi`, lo empaqueta y lo instala
  en `/opt/zen`. El acceso de escritorio y el comando `zen-browser` apuntan a
  esa instalación.

La primera compilación de Zen requiere al menos 30 GB libres y puede tardar
varias horas. Usa `--clean` para limpiar sus artefactos generados o `--launch`
para abrirlo al finalizar.

## Herramientas Fedora

- `fedora-tools/setup_hardware_tuning.sh` ajusta Fedora al HP Pavilion 15-eh0 (Ryzen 5 4500U / Renoir) con copia de seguridad y `--rollback`:
  - **VA-API (`--vaapi`)**: instala `mesa-va-drivers-freeworld` para decodificar H.264/HEVC en VCN 2.0; Mesa de Fedora solo expone MPEG-2, VP9 y JPEG.
  - **Memoria (`--memory`)**: zram con zstd a RAM/2 y sysctl para swap comprimida (`swappiness=180`, `page-cluster=0`, watermarks).
  - **Energía (`--power`)**: perfil tuned `balanced` (tuned-ppd pasa a `balanced-battery` en batería) y `nmi_watchdog=0`.
  - **Btrfs (`--fstab`)**: `noatime` en los subvolúmenes, validado con `findmnt --verify` antes de escribir.
  - **Servicios (`--services`)**: desactiva lo que no aplica a este hardware (agentes de VM invitada, `intel_lpmd`/`thermald`, restos de `livesys`, LVM/RAID/iSCSI, ModemManager, `sssd`, `rsyslog`, `fstrim.timer` con `discard=async`) y cambia `mcelog`, que falla en Zen, por `rasdaemon`. Cada servicio se comprueba antes y la reversión reactiva solo los que desactivó.
  - `--status` muestra el diagnóstico. `amd_pstate` no se puede activar: la BIOS F.32 no expone ACPI `_CPC`.
- `fedora-tools/setup_gamepad_patch.sh` soluciona la detección de mandos Bluetooth y USB (Sony DualShock 4 / DualSense, Xbox, etc.) en juegos de Steam, Lutris, Wine y Proton:
  - **Aislamiento de juegos externos en Lutris (`--lutris-sdl <juego>`)**: Inyecta `PROTON_PREFER_SDL=1` exclusivamente en el juego especificado para evitar que Steam Input cree mandos virtuales que capturen eventos vacíos (por ejemplo en GTA San Andreas con GInput) sin alterar Steam ni afectar a otros juegos.
  - **Limpieza de variables globales**: Migra y retira configuraciones globales obsoletas de HIDRAW/XInput en `environment.d` para evitar conflictos en Steam.
  - **Reglas del sistema y udev**: Verifica e instala `steam-devices` para permisos de acceso directo en `/dev/uinput` y `/dev/hidraw*`.
  - **Estabilidad Bluetooth para Xbox**: Desactiva ERTM (`disable_ertm=1`) de forma selectiva para evitar desconexiones continuas en mandos de Xbox One/Series.
  - **Carga de módulo de kernel**: Asegura la carga automática del módulo `uinput`.
  - **Diagnóstico y pruebas en vivo**: Inspecciona en tiempo real mandos Bluetooth, nodos evdev, hidraw, compatibilidad SDL2 y un monitor de respuesta de botones en vivo.
  - **Rollback granular**: Permite restaurar de forma precisa únicamente los perfiles de Lutris y archivos de sistema administrados por el script.
- `fedora-tools/setup_audio_hifi.sh` configura el subsistema de audio en Fedora Linux para lograr **Alta Fidelidad Pura y Bit-Perfect** hasta el límite del hardware (DAC Realtek ALC623, USB-C y HDMI):
  - **Conmutación dinámica de frecuencias (Bit-Perfect)**: Admite de forma nativa `44.1 kHz`, `48.0 kHz`, `88.2 kHz`, `96.0 kHz`, `176.4 kHz` y `192.0 kHz` sin remuestreo forzado.
  - **Profundidad nativa de 24/32 bits (`S32LE`)**: Aprovecha el rango dinámico completo del hardware (>110 dB) en lugar del estándar recortado de 16 bits.
  - **Calidad de remuestreo audiófilo nivel 14 (`libsoxr`)**: Interpolación sinc de grado de estudio en caso de flujos concurrentes.
  - **Cero alteración digital**: Desactiva remezclas destructivas, pseudo-surround y normalizaciones automáticas; fija el volumen digital PCM de ALSA al 100% (0.00 dB).
  - **Eliminación de pops y latencia**: Desactiva el ahorro de energía agresivo en `snd_hda_intel` (`power_save=0`), manteniendo los osciladores del DAC activos.
  - **Prioridad en tiempo real**: Configura límites PAM (`rtprio 95`, `memlock unlimited`) para evitar cortes de audio (*xruns*).
  - **Bluetooth de alta definición**: Habilita SBC-XQ, prioridad LDAC (HQ 990 kbps forzado) y códecs `aptX`/`aptX HD` con RPM Fusion.
  - **Perfil Maestro Fusión "hifi-loss" (Hi-Fi Lossless Studio Master)**:
    - **Fusión Acústica y Pureza Audiófila**: Unifica la linealidad de estudio, calibración tonal Harman/Mastering de 10 bandas y techo de seguridad dinámico True-Peak de $-0,14\text{ dBFS}$ (`Mult = 0.708`, $-3\text{ dB}$, que compensa el pico combinado de $+2,86\text{ dB}$ del ecualizador), sin distorsión por recorte digital (*hard-clipping*).
    - **Cero Cancelación de Fase (Pureza 100% Estéreo)**: Separación absoluta de canales L/R sin matrices destructivas ni retrasos que causen filtrado de peine (*comb filtering*) o artefactos de compresión, preservando la profundidad y aire del máster de estudio original.
    - **Filtro Pasa-Altos Subsónico Butterworth (25 Hz, $Q=0.707$)**: Protege los transductores internos (NID `0x17`), altavoces externos y auriculares cortando el infrasonido inaudible ($<25\text{ Hz}$), suprimiendo la sobre-excursión mecánica y distorsión por intermodulación (IMD) sin sacrificar la pegada del bajo.
    - **Filtro inteligente de WirePlumber (`filter.smart`)**: El filtro se intercala solo delante de la salida predeterminada (DisplayPort/HDMI, USB-C, Bluetooth o analógico) y la sigue al cambiarla, sin scripts Lua ni reglas de enrutado propias.
    - **Un único volumen**: El filtro está fijo a 0 dB, así que las teclas y el panel mueven siempre el volumen del dispositivo real. El script conserva el volumen del usuario, pone a 0 dB los controles ALSA y limita Plasma al 100% para evitar saturación. Incluye rollback con `-r`.
  - **Altavoces internos del HP Pavilion 15-eh (`61-pavilion-speakers.conf`)**:
    - Se instala solo junto con `hifi-loss` (`-l` o `-a`) cuando se detecta su códec (Realtek ALC287, `103c:87c5`); en otros equipos no se aplica.
    - Actúa únicamente en los altavoces internos (EQ, compresión en dos bandas y limitador); auriculares, HDMI y Bluetooth siguen con `hifi-loss`.
    - Requiere `pipewire-module-filter-chain-lv2` y `lsp-plugins-lv2`, que el script instala si faltan.
  - **Perfil de Referencia Neutro Windows (`65-windows-reference-profile.conf`)**:
    - Para monitorización plana y comparativa, permite activar con `./setup_audio_hifi.sh -w` una cadena 1:1 directa (sin EQ ni crossfeed), con 100% de aislamiento L/R ($-170\text{ dB}$) y el techo medido de Windows ($-0,14\text{ dBFS}$).
  - **Parche de Pines HDA Realtek ALC623 (`alsa-realtek-alc623.fw`)**:
    - Corrige la conmutación de altavoces/auriculares y la baja ganancia de ALSA aplicando los descriptores OEM decodificados de Windows mediante `./setup_audio_hifi.sh -p` hacia `/lib/firmware/` y `/etc/modprobe.d/alsa-alc623-pins.conf`.
  - **Presets de Estudio EasyEffects (Opcional / Alternativo)**:
    - Perfiles para interfaz gráfica (`Dolby Atmos Spatial Studio`, `Dolby Atmos Convolver Studio`, `Apple Spatial Audio Studio` y `LoudnessCrystalEqualizer`).
  - **Diagnóstico y Rollback**: Monitor en vivo del reloj de hardware, sumideros y restauración limpia a los valores por defecto de Fedora.
- `fedora-tools/install_virtualbox.sh` automatiza la instalación y configuración
  completa de VirtualBox en Fedora Linux:
  - Habilita repositorios RPM Fusion (Free y Non-Free).
  - Instala dependencias del kernel y herramientas de construcción (`kernel-devel`, `akmods`, `gcc`, `make`).
  - Detección y soporte completo para UEFI Secure Boot mediante generación e importación de claves MOK (`kmodgenca` / `mokutil`).
  - Compilación y firma forzada de módulos (`akmods --rebuild`) para el kernel en ejecución.
  - Añade al usuario actual al grupo `vboxusers`.
  - Instalación opcional y automatizada del Oracle VM VirtualBox Extension Pack.
- `fedora-tools/setup_browser_mpris.sh` soluciona los problemas del widget **"Reproductor multimedia"** de KDE Plasma con navegadores web (Zen Browser, Firefox, Brave, Chrome):
  - **Causa resuelta**: El reproductor nativo de Firefox/Zen (`widget.mpris.enabled`) omite la duración (`mpris:length`) y mantiene la posición fija en `0`, provocando que el widget de KDE Plasma oculte la barra de progreso (timeline/seekbar) y no permita adelantar o atrasar el audio.
  - **Integración Nativa de Plasma**: Instala y enlaza `plasma-browser-integration` y `playerctl` en Fedora Linux.
  - **Soporte completo para Zen Browser y derivados**: Registra los manifiestos Native Messaging Hosts en `~/.config/zen`, `~/.mozilla` y `/opt/zen`, inyecta la extensión oficial de KDE Plasma y configura directivas empresariales (`policies.json`).
  - **Integración y compatibilidad multimedia en `user.js`**: Garantiza la operatividad del reproductor multimedia y cede el control dinámico a Plasma Browser Integration para habilitar la barra de tiempo, posición en vivo y el progreso de descargas en el panel de KDE Plasma.
  - **Soporte para Brave, Google Chrome y Chromium**: Registra manifiestos nativos y políticas para auto-instalación del complemento de KDE Plasma (`cimiefiiaegbelhefglklhhakcgmhkai`).
  - **Monitor y Diagnóstico en Vivo**: Inspecciona en tiempo real el bus de usuario MPRIS, metadatos (`xesam:title`, `xesam:artist`), duración formateada y posición actual.
  - **Reversión (Rollback)**: Permite restaurar limpiamente la configuración original de perfiles y políticas del sistema.
- `fedora-tools/remove_bloatware.sh` permite desinstalar de forma limpia, modular y segura el bloatware preinstalado en Fedora:
  - **LibreOffice Suite completa**: Writer, Calc, Impress, filtros, unoconv y todos los subpaquetes.
  - **Mozilla Firefox**: Navegador y paquetes de idiomas preinstalados.
  - **Apps accesorias de GNOME**: gnome-tour, gnome-maps, gnome-weather, gnome-contacts y mediawriter.
  - **Seguridad**: Usa `--no-autoremove` para no eliminar dependencias de sistema críticas (como openssl o bibliotecas compartidas).
  - **Detección de navegadores alternativos**: Verifica que Zen Browser, Chrome, Brave o Chromium estén disponibles antes de eliminar Firefox.
  - **Diagnóstico**: Muestra el estado de todos los componentes detectados con `--status`.
- `measurements/` y `TODO/WINDOWS_AUDIO_PROFILE.md`: Suite de medición acústica de caja negra (*black-box*) y reporte técnico exhaustivo para replicación y comparación objetiva entre Windows (Realtek ALC623) y Fedora Linux (PipeWire / ALSA). Incluye parche de pines HDA (`fedora-tools/alsa-realtek-alc623.fw`) y perfil neutro (`fedora-tools/pipewire/65-windows-reference-profile.conf`).
- `TODO/HIFI_LOSS_ARCHITECTURE.md`: Documento de diseño técnico y referencia de la arquitectura nativa del Perfil Maestro Fusión `hifi-loss`. Detalla la integración en las entrañas de PipeWire C/SPA y los filtros inteligentes de WirePlumber, la erradicación de intermediarios, el margen anti-clipping True-Peak de $-0,14\text{ dBFS}$ y el enrutamiento reactivo en caliente para USB-C, DisplayPort y Analógico.

## Personalización y Temas de GRUB (`grub-extractor`)

Conjunto de herramientas para respaldar, extraer y aplicar temas visuales enriquecidos en GRUB2, garantizando compatibilidad multibooot (Linux, Windows y macOS/Hackintosh):

- `grub-extractor/extraer_tema.sh`: Extrae el tema gráfico activo configurado en GRUB (por ejemplo, el tema oficial de Zorin OS) o busca temas instalados en `/usr/share/grub/themes` o `/boot/grub2/themes`, empaquetándolo en un archivo `.tar.gz` para su fácil respaldo o portabilidad a otras máquinas.
- `grub-extractor/aplicar_tema.sh`: Instala y aplica el tema visual de Zorin OS de forma segura en Fedora, Ubuntu, Debian, Arch y derivadas:
  - **Entorno Gráfico Óptimo**: Configura `GRUB_GFXMODE="auto"`, elimina salidas forzadas en modo texto (`console`) y activa `gfxterm`.
  - **Soporte Windows Boot Manager**: Asegura la directiva `GRUB_DISABLE_OS_PROBER=false` en `/etc/default/grub` para que `os-prober` reconozca particiones de Windows automáticamente.
  - **Detección Automática de OpenCore (macOS / Hackintosh)**: Escanea la NVRAM mediante `efibootmgr` y las particiones EFI FAT32 (`/EFI/OC/OpenCore.efi`). Si detecta OpenCore, genera `/etc/grub.d/35_opencore` con las clases `--class macos --class os`, permitiendo que el tema Zorin aplique de forma nativa su icono oficial de Apple en el selector de arranque gráfico.
  - **Actualización Segura**: Detecta la distribución y ejecuta el regenerador canónico correspondiente (`grub2-mkconfig -o /boot/grub2/grub.cfg` en Fedora o `update-grub` en Debian/Ubuntu).

## Requisitos

Para los perfiles tarball: `curl`, `tar`, `find`, `grep`, `cut`, `uniq` y
`wc`. Las herramientas Gentoo verifican sus dependencias adicionales y, cuando
corresponde, las solicitan con Portage.

## Licencia

Software libre: puedes usarlo, modificarlo y distribuirlo.
