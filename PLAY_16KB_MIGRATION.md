# Play Store 16 KB Migration (Android Native Libraries)

Questo plugin contiene dipendenze native (`.so`) e richiede un controllo esplicito per la compatibilita' 16 KB.

## Perche' serve

Google Play richiede il supporto 16 KB per nuove pubblicazioni/aggiornamenti che targettano Android 15+.

Data chiave: **1 novembre 2025**.

Riferimento ufficiale:

- https://developer.android.com/guide/practices/page-sizes

## Cosa e' gia' stato preparato nel plugin

- `MMKV` aggiornato in [src/android/build.gradle](C:/Users/Ansel002/Documents/GitHub/UVCCamera-1.0.0/src/android/build.gradle:39) da `1.2.12` a `2.4.0`.
- Script diagnostico aggiunto: [tools/scan-16kb-native-libs.ps1](C:/Users/Ansel002/Documents/GitHub/UVCCamera-1.0.0/tools/scan-16kb-native-libs.ps1).

## Step 1: Scansione plugin + AAB/APK

Da root repo plugin:

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\scan-16kb-native-libs.ps1
```

Con archivio finale dell'app:

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\scan-16kb-native-libs.ps1 -ArchivePath "C:\path\to\app-release.aab"
```

Note:

- Se `llvm-readelf` e' disponibile (SDK/NDK), lo script calcola anche l'allineamento ELF.
- Se non e' disponibile, lo script elenca comunque tutte le librerie native incluse.

## Step 2: Librerie che richiedono rebuild vendor

Queste vengono da AAR locali e non si sistemano con sole flag Gradle:

- `libuvc-release.aar`:
- `libUVCCamera.so`
- `libusb100.so`
- `libuvc.so`
- `libjpeg-turbo1500.so`
- `libnative-release.aar`:
- `libnativelib.so`

Azione richiesta:

- ottenere AAR aggiornate dal vendor con build 16 KB
- oppure rebuildare i moduli nativi con NDK recente e supporto 16 KB.

## Step 3: Librerie che arrivano da altre dipendenze app

Se nel tuo AAB compaiono ancora:

- `libcomPro.so`
- `libmmkv.so`

allora non arrivano solo da questo plugin, ma da una dipendenza del progetto host (o altro plugin).

Per isolare la sorgente nel progetto Android host:

```powershell
cd platforms\android
.\gradlew :app:dependencies --configuration releaseRuntimeClasspath > deps-release.txt
```

Poi cerca in `deps-release.txt` i moduli legati a:

- `com.tencent:mmkv`
- componenti vendor che portano `libcomPro.so`.

## Step 4: Ridurre superficie ABI (opzionale ma utile)

Se non ti serve emulator x86/x86_64 in produzione, nel progetto host puoi limitare ABI:

```gradle
android {
    defaultConfig {
        ndk {
            abiFilters "arm64-v8a", "armeabi-v7a"
        }
    }
}
```

Questo aiuta a non distribuire librerie x86/x86_64 non necessarie, ma non sostituisce il fix 16 KB su `arm64-v8a`.

## Step 5: Verifica finale prima upload

1. Rigenera AAB release.
2. Riesegui lo script su AAB.
3. Verifica in Play Console (App Bundle Explorer) che non compaiano piu' warning 16 KB.

