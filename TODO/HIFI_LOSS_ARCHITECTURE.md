# Arquitectura Técnica Nativa del Perfil Maestro "hifi-loss" (Hi-Fi Lossless Studio Master)

Documento técnico sobre el diseño acústico, enrutamiento dinámico y ejecución en las entrañas de **PipeWire 1.6+** y **WirePlumber 0.5+**, sin intermediarios externos, sin scripts en segundo plano y sin servicios de systemd.

---

## 1. Motivación y Principios de Diseño

El perfil **`hifi-loss`** surge para superar la fidelidad de reproducción de audio de sistemas operativos comerciales (como Windows 11 WASAPI Shared Mode), resolviendo los problemas críticos de distorsión, pérdida de fase y enrutamiento en Linux:

1. **Pureza de Ejecución ("En las vísceras del sistema"):**
   - Cero procesos de usuario adicionales (sin demonios en Python, Bash o wrappers).
   - Cero servicios o temporizadores de `systemd` que actúen como intermediarios o parches.
   - Todo el procesamiento de señal digital (DSP) se ejecuta en **C/SPA** dentro de los hilos de baja latencia de `pipewire`.
   - El enrutamiento lo resuelve la política de filtros inteligentes incluida en `wireplumber` (`filter.smart`), sin scripts propios.

2. **Cero Distorsión y Cero Clipping (True-Peak Headroom):**
   - En grabaciones masterizadas a $0\text{ dBFS}$ (frecuentes en pistas FLAC / Hi-Res), cualquier realce de ecualización positivo empuja las muestras al rango $> 1.0$, provocando recorte digital severo (*hard-clipping* y recorte inter-muestra) al convertir a PCM entero (`S32LE`).
   - El pico combinado real del ecualizador es de $+2{,}86\text{ dB}$ (~58 Hz, porque las bandas de 32 y 64 Hz se suman). `hifi-loss` aplica una pre-atenuación de $-3\text{ dB}$ (`Mult = 0.708`), que deja el techo en $-0.14\text{ dBFS}$. Si se cambia una banda hay que recalcular este valor.

3. **Cero Cancelación de Fase (Pureza Estéreo 1:1):**
   - Se descartaron por completo las matrices de resta cruzada invertida (como `L = L - 0.05*R`) y filtros con retraso desfasado que causaban filtrado de peine (*comb-filtering*), emulando artefactos de compresión con pérdidas (sensación de "MP3 a 190 kbps").
   - El máster de estudio conserva el $100\%$ de su coherencia espectral y separación estéreo original.

4. **Soberanía Absoluta del Volumen del Usuario y Cero Doble Atenuación:**
   - Queda terminantemente prohibido dejar salidas de hardware estranguladas o con atenuación en cascada.
   - Solo existe un volumen: el del dispositivo real. El filtro está bloqueado a $0\text{ dB}$ (`channelmix.lock-volumes`), por lo que las teclas y el panel no pueden desincronizarse.
   - El script pone a $0\text{ dB}$ los controles ALSA con WirePlumber detenido, de modo que al arrancar se restaura el volumen del usuario, y limita Plasma al 100%.

---

## 2. Diagrama de la Arquitectura del Sistema

```mermaid
flowchart TD
    subgraph Apps [Aplicaciones del Usuario]
        A1[Zen Browser]
        A2[Telegram Desktop]
        A3[Spotify / Reproductores FLAC]
    end

    subgraph DSPCore [C Core: libpipewire-module-filter-chain]
        SinkNode[hifi_loss_sink<br>Audio/Sink con filter.smart<br>Volumen fijo a 0 dB]
        HP[Butterworth High-Pass 25 Hz Q=0.7071<br>Protección contra IMD e infrasonido]
        EQ[10-Band Harman/Mastering Peaking EQ<br>Pico combinado +2.86 dB @ 58Hz, medios transparentes]
        Headroom[True-Peak Multiplier Mult=0.708<br>Techo de -0.14 dBFS anti-clipping]
        OutNode[hifi_loss_playback<br>Stream/Output/Audio]
    end

    subgraph WPCore [C Core: WirePlumber Linking Policy Engine]
        Smart[Política de filtros inteligentes<br>Sigue a la salida predeterminada]
    end

    subgraph Hardware [DACs Físicos y Controladores Kernel ALSA]
        Realtek[Realtek ALC623 Analógico AIO]
        USBC[USB-C DAC / Auriculares JBL Tune 520C]
        DisplayPort[AMD Renoir HDMI / DisplayPort 3]
    end

    Apps --> SinkNode

    SinkNode --> HP --> EQ --> Headroom --> OutNode

    OutNode --> Smart
    Smart ==>|Volumen único del dispositivo| Realtek
    Smart ==>|Volumen único del dispositivo| USBC
    Smart ==>|Volumen único del dispositivo| DisplayPort
```

---

## 3. Desglose de Componentes

### 3.1. Procesamiento Acústico en C/SPA (`60-hifi-loss.conf`)
- **Ubicación:** `~/.config/pipewire/pipewire.conf.d/60-hifi-loss.conf` (y `/etc/pipewire/pipewire.conf.d/` en instalación global).
- **Módulo:** `libpipewire-module-filter-chain`.
- **Etapas de Filtrado:**
  1. **Aislamiento de Entrada:** Nodos lineales `copy` para $L$ y $R$.
  2. **Filtro Pasa-Altos Subsónico Butterworth 25 Hz ($Q = 0.7071$):**
     - Suprime señales infrasónicas inaudibles ($< 25\text{ Hz}$) que agotan el recorrido mecánico de los transductores y generan distorsión por intermodulación (IMD).
  3. **Curva de Referencia Audiófila Harman/Mastering (10 Bandas):**
     - $32\text{ Hz}$ ($+2.2\text{ dB}$, $Q=0.8$): Pegada de sub-graves limpia.
     - $64\text{ Hz}$ ($+1.8\text{ dB}$, $Q=0.9$): Graves cálidos y definidos.
     - $125\text{ Hz}$ ($+0.8\text{ dB}$, $Q=1.0$): Transición de bajos sin embarramiento.
     - $250\text{ Hz}$ ($-0.8\text{ dB}$, $Q=1.2$): Supresión quirúrgica de resonancias huecas.
     - $500\text{ Hz} - 1000\text{ Hz}$ ($0.0\text{ dB}$): Medios 100% neutros para voces limpias.
     - $2000\text{ Hz}$ ($+0.8\text{ dB}$, $Q=1.1$): Presencia e inteligibilidad vocal.
     - $4000\text{ Hz}$ ($+1.2\text{ dB}$, $Q=1.0$): Definición tímbrica de instrumentos.
     - $8000\text{ Hz}$ ($+1.6\text{ dB}$, $Q=0.9$): Claridad y brillo sin asperezas.
     - $14000\text{ Hz}$ ($+2.0\text{ dB}$, $Q=0.7$): Extensión aérea sedosa (*Air Band*).
  4. **Etapa Anti-Clipping True-Peak:**
     - Nodos lineales con `Mult = 0.708` ($-3\text{ dB}$), que absorben el pico de $+2{,}86\text{ dB}$ del ecualizador.

### 3.2. Enrutamiento (`filter.smart`)
- **Ubicación:** propiedades `capture.props` de `60-hifi-loss.conf`. No hay scripts Lua ni reglas de enrutado propias.
- **Mecanismo:** WirePlumber 0.5+ intercala el filtro entre las aplicaciones y la salida predeterminada, y lo mueve cuando esta cambia. Al no definir `filter.smart.target`, sirve para cualquier dispositivo.
- **Importante:** `hifi_loss_sink` **no** debe ser la salida predeterminada. La predeterminada es siempre el dispositivo real.

### 3.3. Diseño anterior retirado
Hasta diciembre de 2026 `hifi_loss_sink` era la salida predeterminada, con `hifi-loss-router.lua` y `60-hifi-loss-routing.conf` forzando los flujos hacia él. Eso dejaba dos volúmenes en serie, que se desincronizaban y permitían amplificar por encima de 0 dB. El script elimina esos archivos al instalar.

---

## 4. Validación Técnica y Verificación de Estado

Para verificar en tiempo real que el pipeline está activo y operando en las entrañas del sistema:

1. **Comprobar enlaces activos entre nodos:**
   ```bash
   pw-link -l
   ```
   *Salida esperada:*
   ```text
   Telegram:output_FL -> hifi_loss_sink:playback_FL
   hifi_loss_playback:output_FL -> alsa_output.pci-...analog-stereo:playback_FL
   ```

2. **Verificar que no existen procesos intermediarios:**
   ```bash
   ps aux | grep -E "hifi|router|easyeffects" | grep -v grep
   ```
   *Salida esperada:* Vacía (0 procesos externos).

3. **Verificar que el filtro sigue a 0 dB:**
   ```bash
   pactl get-sink-volume hifi_loss_sink
   ```
   *Salida esperada:* 100% / 0,00 dB, aunque se cambie el volumen.

4. **Verificar conmutación en caliente hacia otro dispositivo (ej. USB-C o HDMI):**
   ```bash
   wpctl set-default <ID_DISPOSITIVO_FISICO>
   pw-link -l | grep "hifi_loss_playback"
   ```
   *Salida esperada:* Los enlaces se mueven instantáneamente al nuevo dispositivo físico sin reiniciar ningún servicio.

---

## 5. Mantenimiento y Despliegue

El script [`fedora-tools/setup_audio_hifi.sh`](../fedora-tools/setup_audio_hifi.sh) gestiona de forma centralizada la instalación, actualización y diagnóstico:

- **Modo Usuario (sin privilegios root):**
  ```bash
  ./fedora-tools/setup_audio_hifi.sh -l
  ```
  Instala el filtro en `~/.config/pipewire/` y reinicia los servicios de usuario.

- **Modo Sistema (con privilegios root):**
  ```bash
  sudo ./fedora-tools/setup_audio_hifi.sh -l
  ```
  Instala el filtro en `/etc/pipewire/` para todos los usuarios y retira la copia de `~/.config`, porque PipeWire cargaría ambas y el EQ se aplicaría dos veces.
