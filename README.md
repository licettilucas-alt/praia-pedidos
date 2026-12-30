# Praia Pedidos

Aplicativo Android nativo (WebView + ponte Java nativa pura, sem dependências externas) para gestão ágil de pedidos, caixa e entregas em barracas e quiosques de praia.

## Principais Recursos Nativos

- **Persistência local rápida (`SharedPreferences`)**: salva e restaura o estado completo da operação offline via `AndroidBridge.loadState()` e `AndroidBridge.saveState(json)`.
- **Envio direto para WhatsApp**: formata automaticamente números brasileiros (DDD + número com prefixo `55`) e abre o WhatsApp / WhatsApp Business mesmo no Android 11+ (`<queries>` configurado no `AndroidManifest.xml`).
- **GPS nativo com alta precisão**: consulta `GPS_PROVIDER` e `NETWORK_PROVIDER` com tratamento automático de permissão em tempo de execução e timeout de 12 segundos.
- **Agenda de contatos**: seleciona cliente e telefone diretamente dos contatos do aparelho via `ContactsContract.CommonDataKinds.Phone` sem precisar de permissão global `READ_CONTACTS`.
- **Fechamento de expediente em PDF A4 real**: gera relatório profissional paginado (`android.graphics.pdf.PdfDocument`), salva cópia em `Downloads/PraiaPedidos` no Android 10+ (`MediaStore.Downloads`) e abre o Share Sheet via `PdfShareProvider` (`ContentProvider` seguro próprio).

## Estrutura do Projeto

```text
praia-pedidos/
├── AndroidManifest.xml
├── build.ps1
├── README.md
├── assets/
│   └── index.html                  # Interface web mobile-first
├── res/
│   ├── mipmap-mdpi/ic_launcher.png
│   ├── mipmap-hdpi/ic_launcher.png
│   ├── mipmap-xhdpi/ic_launcher.png
│   ├── mipmap-xxhdpi/ic_launcher.png
│   ├── mipmap-xxxhdpi/ic_launcher.png
│   └── values/
│       ├── strings.xml
│       └── styles.xml
├── scripts/
│   └── generate-icons.ps1          # Gera os 5 ícones PNG do app
└── src/com/praiapedidos/app/
    ├── MainActivity.java           # WebView, AndroidBridge e gerador PDF A4
    └── PdfShareProvider.java       # ContentProvider somente leitura para PDFs
```

## Requisitos de Compilação

- **Windows** com PowerShell 5.1+
- **JDK 17** (ou JDK 8+) no `PATH` (`javac`, `jar`, `keytool`)
- **Android SDK 30** em `%LOCALAPPDATA%\Android\Sdk` (ou `ANDROID_HOME`) com:
  - `platforms\android-30\android.jar`
  - `build-tools\30.0.3` (`aapt2`, `d8`, `zipalign`, `apksigner`)

## Como Gerar os Ícones

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\generate-icons.ps1
```

## Como Compilar o APK

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
```

O APK assinado será gerado em:

```text
dist\praia-pedidos-v1.0.0.apk
```

## Instalação via ADB

```powershell
adb install -r .\dist\praia-pedidos-v1.0.0.apk
```

Para abrir o aplicativo solicitando a fixação do atalho na tela inicial (Android 8+ via `ShortcutManager`):

```powershell
adb shell am start -n com.praiapedidos.app/.MainActivity --ez pin_shortcut true
```
