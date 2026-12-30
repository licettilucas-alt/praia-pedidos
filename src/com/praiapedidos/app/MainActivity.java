package com.praiapedidos.app;

import android.Manifest;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.pm.ShortcutInfo;
import android.content.pm.ShortcutManager;
import android.database.Cursor;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.Icon;
import android.graphics.pdf.PdfDocument;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.provider.ContactsContract;
import android.provider.MediaStore;
import android.webkit.GeolocationPermissions;
import android.webkit.JavascriptInterface;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.URLEncoder;
import java.text.DecimalFormat;
import java.text.DecimalFormatSymbols;
import java.util.Locale;

/**
 * Activity principal do aplicativo Praia Pedidos.
 * Hospeda a interface mobile-first em WebView e expõe recursos nativos via AndroidBridge.
 */
public class MainActivity extends Activity {

    private static final String PREFS_NAME = "praia_pedidos_v1";
    private static final String PREFS_KEY_STATE = "app_state";
    private static final String APP_URL = "file:///android_asset/index.html";

    private static final int REQ_CODE_LOCATION = 1001;
    private static final int REQ_CODE_PICK_CONTACT = 1002;
    private static final long GPS_TIMEOUT_MS = 12000L;
    private static final long FRESH_LOCATION_MAX_AGE_MS = 90000L;
    private static final float FRESH_LOCATION_MAX_ACCURACY_M = 40f;

    private WebView webView;
    private Handler mainHandler;
    private LocationManager locationManager;
    private LocationListener activeLocationListener;
    private Runnable gpsTimeoutRunnable;
    private Location fallbackBestLocation;
    private boolean gpsRequestInProgress = false;
    private boolean pendingGpsAfterPermission = false;

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        mainHandler = new Handler(Looper.getMainLooper());
        locationManager = (LocationManager) getSystemService(Context.LOCATION_SERVICE);

        webView = new WebView(this);
        setContentView(webView);

        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setDatabaseEnabled(true);
        settings.setAllowFileAccess(true);
        settings.setAllowContentAccess(true);
        settings.setUseWideViewPort(true);
        settings.setLoadWithOverviewMode(true);
        settings.setSupportZoom(false);
        settings.setBuiltInZoomControls(false);
        settings.setDisplayZoomControls(false);
        settings.setCacheMode(WebSettings.LOAD_DEFAULT);

        webView.setWebChromeClient(new WebChromeClient() {
            @Override
            public void onGeolocationPermissionsShowPrompt(String origin, GeolocationPermissions.Callback callback) {
                callback.invoke(origin, true, false);
            }
        });

        webView.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                Uri uri = request != null ? request.getUrl() : null;
                if (uri == null) {
                    return false;
                }
                String scheme = uri.getScheme();
                if ("file".equalsIgnoreCase(scheme)) {
                    return false;
                }
                try {
                    Intent intent = new Intent(Intent.ACTION_VIEW, uri);
                    startActivity(intent);
                    return true;
                } catch (ActivityNotFoundException e) {
                    showToastOnUi("Nenhum aplicativo disponível para abrir este link.");
                    return true;
                }
            }
        });

        webView.addJavascriptInterface(new AndroidBridge(), "AndroidBridge");
        webView.loadUrl(APP_URL);

        handlePinShortcutIntent(getIntent());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        handlePinShortcutIntent(intent);
    }

    private void handlePinShortcutIntent(Intent intent) {
        if (intent != null && intent.getBooleanExtra("pin_shortcut", false)) {
            intent.removeExtra("pin_shortcut");
            mainHandler.postDelayed(new Runnable() {
                @Override
                public void run() {
                    if (!isFinishing() && !isDestroyed()) {
                        requestHomeScreenShortcut();
                    }
                }
            }, 600L);
        }
    }

    @SuppressWarnings("deprecation")
    private void requestHomeScreenShortcut() {
        Intent launchIntent = new Intent(this, MainActivity.class);
        launchIntent.setAction(Intent.ACTION_MAIN);
        launchIntent.addCategory(Intent.CATEGORY_LAUNCHER);
        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                ShortcutManager shortcutManager = getSystemService(ShortcutManager.class);
                if (shortcutManager != null && shortcutManager.isRequestPinShortcutSupported()) {
                    ShortcutInfo shortcutInfo = new ShortcutInfo.Builder(this, "praia_pedidos_home_shortcut")
                            .setShortLabel("Praia Pedidos")
                            .setLongLabel("Praia Pedidos")
                            .setIcon(Icon.createWithResource(this, R.mipmap.ic_launcher))
                            .setIntent(launchIntent)
                            .build();
                    shortcutManager.requestPinShortcut(shortcutInfo, null);
                } else {
                    showToastOnUi("O launcher atual não suporta fixar atalhos automaticamente.");
                }
            } catch (Exception e) {
                showToastOnUi("Não foi possível criar o atalho na tela inicial.");
            }
        } else {
            try {
                Intent addIntent = new Intent("com.android.launcher.action.INSTALL_SHORTCUT");
                addIntent.putExtra(Intent.EXTRA_SHORTCUT_INTENT, launchIntent);
                addIntent.putExtra(Intent.EXTRA_SHORTCUT_NAME, "Praia Pedidos");
                addIntent.putExtra(
                        Intent.EXTRA_SHORTCUT_ICON_RESOURCE,
                        Intent.ShortcutIconResource.fromContext(this, R.mipmap.ic_launcher)
                );
                addIntent.putExtra("duplicate", false);
                sendBroadcast(addIntent);
                showToastOnUi("Atalho Praia Pedidos enviado para a tela inicial.");
            } catch (Exception e) {
                showToastOnUi("Não foi possível criar o atalho na tela inicial.");
            }
        }
    }

    @Override
    public void onBackPressed() {
        if (webView == null) {
            super.onBackPressed();
            return;
        }
        webView.evaluateJavascript(
                "(function(){ return (typeof window.onAndroidBack === 'function') ? !!window.onAndroidBack() : false; })()",
                new ValueCallback<String>() {
                    @Override
                    public void onReceiveValue(String value) {
                        if ("true".equals(value)) {
                            return;
                        }
                        if (webView != null && webView.canGoBack()) {
                            webView.goBack();
                        } else {
                            MainActivity.super.onBackPressed();
                        }
                    }
                }
        );
    }

    @Override
    protected void onDestroy() {
        stopGpsUpdates();
        if (webView != null) {
            webView.removeJavascriptInterface("AndroidBridge");
            webView.stopLoading();
            webView.destroy();
            webView = null;
        }
        super.onDestroy();
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == REQ_CODE_LOCATION) {
            boolean granted = false;
            if (grantResults != null) {
                for (int res : grantResults) {
                    if (res == PackageManager.PERMISSION_GRANTED) {
                        granted = true;
                        break;
                    }
                }
            }
            if (granted && pendingGpsAfterPermission) {
                pendingGpsAfterPermission = false;
                startGpsAcquisition();
            } else {
                pendingGpsAfterPermission = false;
                sendGpsError("Permissão de localização negada pelo usuário.");
            }
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_CODE_PICK_CONTACT) {
            if (resultCode != RESULT_OK || data == null || data.getData() == null) {
                return;
            }
            Uri contactUri = data.getData();
            String[] projection = new String[]{
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                    ContactsContract.CommonDataKinds.Phone.NUMBER
            };
            Cursor cursor = null;
            try {
                cursor = getContentResolver().query(contactUri, projection, null, null, null);
                if (cursor != null && cursor.moveToFirst()) {
                    int nameIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME);
                    int numIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER);
                    String name = (nameIdx >= 0 && cursor.getString(nameIdx) != null) ? cursor.getString(nameIdx).trim() : "";
                    String phone = (numIdx >= 0 && cursor.getString(numIdx) != null) ? cursor.getString(numIdx).trim() : "";

                    String js = "if (typeof window.onNativeContactPicked === 'function') {"
                            + " window.onNativeContactPicked("
                            + JSONObject.quote(name) + ", " + JSONObject.quote(phone)
                            + "); }";
                    dispatchJs(js);
                }
            } catch (Exception e) {
                showToastOnUi("Não foi possível ler o contato selecionado.");
            } finally {
                if (cursor != null) {
                    cursor.close();
                }
            }
        }
    }

    private void dispatchJs(final String script) {
        runOnUiThread(new Runnable() {
            @Override
            public void run() {
                if (webView != null && !isFinishing() && !isDestroyed()) {
                    webView.evaluateJavascript(script, null);
                }
            }
        });
    }

    private void showToastOnUi(final String msg) {
        if (msg == null || msg.trim().isEmpty()) {
            return;
        }
        runOnUiThread(new Runnable() {
            @Override
            public void run() {
                Toast.makeText(MainActivity.this, msg, Toast.LENGTH_SHORT).show();
            }
        });
    }

    private void sendGpsResult(Location loc) {
        if (loc == null) {
            sendGpsError("Coordenadas indisponíveis.");
            return;
        }
        String provider = loc.getProvider() != null ? loc.getProvider() : "unknown";
        String js = String.format(
                Locale.US,
                "if (typeof window.onNativeGpsResult === 'function') { window.onNativeGpsResult(%.7f, %.7f, %.2f, %s); }",
                loc.getLatitude(),
                loc.getLongitude(),
                loc.getAccuracy(),
                JSONObject.quote(provider)
        );
        dispatchJs(js);
    }

    private void sendGpsError(String message) {
        String safeMsg = (message != null && !message.isEmpty()) ? message : "Erro ao obter localização GPS.";
        String js = "if (typeof window.onNativeGpsError === 'function') { window.onNativeGpsError("
                + JSONObject.quote(safeMsg) + "); }";
        dispatchJs(js);
    }

    private boolean hasLocationPermission() {
        return checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
                || checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED;
    }

    @SuppressLint("MissingPermission")
    private void startGpsAcquisition() {
        if (locationManager == null) {
            sendGpsError("Serviço de localização indisponível neste dispositivo.");
            return;
        }
        if (!hasLocationPermission()) {
            pendingGpsAfterPermission = true;
            requestPermissions(
                    new String[]{
                            Manifest.permission.ACCESS_FINE_LOCATION,
                            Manifest.permission.ACCESS_COARSE_LOCATION
                    },
                    REQ_CODE_LOCATION
            );
            return;
        }

        stopGpsUpdates();
        gpsRequestInProgress = true;
        fallbackBestLocation = null;

        boolean gpsEnabled = false;
        boolean networkEnabled = false;
        try {
            gpsEnabled = locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER);
        } catch (Exception ignored) {
        }
        try {
            networkEnabled = locationManager.isProviderEnabled(LocationManager.NETWORK_PROVIDER);
        } catch (Exception ignored) {
        }

        Location lastGps = null;
        Location lastNet = null;
        try {
            lastGps = locationManager.getLastKnownLocation(LocationManager.GPS_PROVIDER);
        } catch (Exception ignored) {
        }
        try {
            lastNet = locationManager.getLastKnownLocation(LocationManager.NETWORK_PROVIDER);
        } catch (Exception ignored) {
        }

        fallbackBestLocation = pickBetterLocation(lastGps, lastNet);

        if (fallbackBestLocation != null && isFreshAndAccurate(fallbackBestLocation)) {
            gpsRequestInProgress = false;
            sendGpsResult(fallbackBestLocation);
            return;
        }

        if (!gpsEnabled && !networkEnabled) {
            gpsRequestInProgress = false;
            if (fallbackBestLocation != null) {
                sendGpsResult(fallbackBestLocation);
            } else {
                sendGpsError("Localização/GPS desativado. Ative o GPS do aparelho e tente novamente.");
            }
            return;
        }

        activeLocationListener = new LocationListener() {
            @Override
            public void onLocationChanged(Location location) {
                if (!gpsRequestInProgress || location == null) {
                    return;
                }
                fallbackBestLocation = pickBetterLocation(location, fallbackBestLocation);
                // Se já veio do GPS ou tem precisão boa, entrega imediatamente
                if (LocationManager.GPS_PROVIDER.equals(location.getProvider()) || location.getAccuracy() <= 50f) {
                    stopGpsUpdates();
                    sendGpsResult(location);
                }
            }

            @Override
            @SuppressWarnings("deprecation")
            public void onStatusChanged(String provider, int status, Bundle extras) {
            }

            @Override
            public void onProviderEnabled(String provider) {
            }

            @Override
            public void onProviderDisabled(String provider) {
            }
        };

        try {
            if (gpsEnabled) {
                locationManager.requestLocationUpdates(
                        LocationManager.GPS_PROVIDER, 0L, 0f, activeLocationListener, Looper.getMainLooper());
            }
            if (networkEnabled) {
                locationManager.requestLocationUpdates(
                        LocationManager.NETWORK_PROVIDER, 0L, 0f, activeLocationListener, Looper.getMainLooper());
            }
        } catch (Exception e) {
            stopGpsUpdates();
            if (fallbackBestLocation != null) {
                sendGpsResult(fallbackBestLocation);
            } else {
                sendGpsError("Falha ao iniciar leitura de GPS: " + e.getMessage());
            }
            return;
        }

        gpsTimeoutRunnable = new Runnable() {
            @Override
            public void run() {
                if (!gpsRequestInProgress) {
                    return;
                }
                Location best = fallbackBestLocation;
                stopGpsUpdates();
                if (best != null) {
                    sendGpsResult(best);
                } else {
                    sendGpsError("Tempo esgotado (12s) ao buscar sinal de GPS. Tente em área aberta.");
                }
            }
        };
        mainHandler.postDelayed(gpsTimeoutRunnable, GPS_TIMEOUT_MS);
    }

    private void stopGpsUpdates() {
        gpsRequestInProgress = false;
        if (gpsTimeoutRunnable != null) {
            mainHandler.removeCallbacks(gpsTimeoutRunnable);
            gpsTimeoutRunnable = null;
        }
        if (locationManager != null && activeLocationListener != null) {
            try {
                locationManager.removeUpdates(activeLocationListener);
            } catch (Exception ignored) {
            }
            activeLocationListener = null;
        }
    }

    private static boolean isFreshAndAccurate(Location loc) {
        long ageMs = System.currentTimeMillis() - loc.getTime();
        return ageMs >= 0 && ageMs <= FRESH_LOCATION_MAX_AGE_MS
                && loc.hasAccuracy()
                && loc.getAccuracy() <= FRESH_LOCATION_MAX_ACCURACY_M;
    }

    private static Location pickBetterLocation(Location a, Location b) {
        if (a == null) {
            return b;
        }
        if (b == null) {
            return a;
        }
        long timeDelta = a.getTime() - b.getTime();
        if (timeDelta > 120000L) {
            return a;
        }
        if (timeDelta < -120000L) {
            return b;
        }
        return a.getAccuracy() <= b.getAccuracy() ? a : b;
    }

    /**
     * Ponte JavaScript <-> Android Nativo.
     */
    public class AndroidBridge {

        @JavascriptInterface
        public String loadState() {
            SharedPreferences prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE);
            return prefs.getString(PREFS_KEY_STATE, "");
        }

        @JavascriptInterface
        public void saveState(String json) {
            SharedPreferences prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE);
            prefs.edit().putString(PREFS_KEY_STATE, json != null ? json : "").apply();
        }

        @JavascriptInterface
        public void openWhatsApp(final String phone, final String message) {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    try {
                        String digits = phone != null ? phone.replaceAll("[^0-9]", "") : "";
                        if ((digits.length() == 10 || digits.length() == 11) && !digits.startsWith("55")) {
                            digits = "55" + digits;
                        }

                        String encodedText = URLEncoder.encode(message != null ? message : "", "UTF-8");
                        StringBuilder urlBuilder = new StringBuilder("https://api.whatsapp.com/send?");
                        if (!digits.isEmpty()) {
                            urlBuilder.append("phone=").append(digits).append("&");
                        }
                        urlBuilder.append("text=").append(encodedText);

                        Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(urlBuilder.toString()));
                        startActivity(intent);
                    } catch (ActivityNotFoundException e) {
                        showToastOnUi("WhatsApp ou navegador não encontrado para abrir a mensagem.");
                    } catch (Exception e) {
                        showToastOnUi("Não foi possível abrir o WhatsApp: " + e.getMessage());
                    }
                }
            });
        }

        @JavascriptInterface
        public void requestGpsLocation() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
                        pendingGpsAfterPermission = true;
                        requestPermissions(
                                new String[]{
                                        Manifest.permission.ACCESS_FINE_LOCATION,
                                        Manifest.permission.ACCESS_COARSE_LOCATION
                                },
                                REQ_CODE_LOCATION
                        );
                    } else {
                        startGpsAcquisition();
                    }
                }
            });
        }

        @JavascriptInterface
        public void pickPhoneContact() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    try {
                        Intent intent = new Intent(Intent.ACTION_PICK, ContactsContract.CommonDataKinds.Phone.CONTENT_URI);
                        startActivityForResult(intent, REQ_CODE_PICK_CONTACT);
                    } catch (ActivityNotFoundException e) {
                        showToastOnUi("Nenhum aplicativo de contatos disponível neste aparelho.");
                    } catch (Exception e) {
                        showToastOnUi("Erro ao abrir agenda de contatos.");
                    }
                }
            });
        }

        @JavascriptInterface
        public void generateAndSharePdf(final String filename, final String reportJson) {
            new Thread(new Runnable() {
                @Override
                public void run() {
                    try {
                        final String safeName = sanitizePdfFilename(filename);
                        File pdfsDir = new File(getCacheDir(), "pdfs");
                        if (!pdfsDir.exists() && !pdfsDir.mkdirs()) {
                            throw new IOException("Não foi possível criar pasta temporária de PDFs.");
                        }

                        File outputFile = new File(pdfsDir, safeName);
                        JSONObject report = new JSONObject(reportJson != null && !reportJson.trim().isEmpty() ? reportJson : "{}");
                        PdfReportGenerator.generate(outputFile, report);

                        // Salva também uma cópia em Downloads no Android 10+ (API 29+)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            copyPdfToMediaStoreDownloads(outputFile, safeName);
                        }

                        final Uri contentUri = PdfShareProvider.getUriForFile(safeName);
                        final String storeName = report.optString("storeName", "Praia Pedidos");
                        final String dateLabel = report.optString("dateLabel", "");

                        runOnUiThread(new Runnable() {
                            @Override
                            public void run() {
                                try {
                                    Intent shareIntent = new Intent(Intent.ACTION_SEND);
                                    shareIntent.setType("application/pdf");
                                    shareIntent.putExtra(Intent.EXTRA_STREAM, contentUri);
                                    shareIntent.putExtra(Intent.EXTRA_SUBJECT, "Fechamento - " + storeName + (dateLabel.isEmpty() ? "" : " (" + dateLabel + ")"));
                                    shareIntent.putExtra(Intent.EXTRA_TEXT, "Relatório de fechamento de expediente gerado pelo Praia Pedidos.");
                                    shareIntent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                                    shareIntent.setClipData(ClipData.newRawUri(safeName, contentUri));

                                    Intent chooser = Intent.createChooser(shareIntent, "Compartilhar Relatório PDF");
                                    chooser.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                                    startActivity(chooser);

                                    dispatchJs("if (typeof window.onNativePdfResult === 'function') { window.onNativePdfResult(true, "
                                            + JSONObject.quote(safeName) + "); }");
                                } catch (Exception e) {
                                    showToastOnUi("PDF salvo, mas não foi possível abrir o compartilhamento.");
                                    dispatchJs("if (typeof window.onNativePdfResult === 'function') { window.onNativePdfResult(false, "
                                            + JSONObject.quote("Erro ao abrir compartilhamento: " + e.getMessage()) + "); }");
                                }
                            }
                        });
                    } catch (final Exception e) {
                        showToastOnUi("Erro ao gerar PDF: " + e.getMessage());
                        dispatchJs("if (typeof window.onNativePdfResult === 'function') { window.onNativePdfResult(false, "
                                + JSONObject.quote(e.getMessage() != null ? e.getMessage() : "Erro ao gerar PDF") + "); }");
                    }
                }
            }).start();
        }

        @JavascriptInterface
        public void copyToClipboard(final String text) {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
                    if (cm != null) {
                        ClipData clip = ClipData.newPlainText("Praia Pedidos", text != null ? text : "");
                        cm.setPrimaryClip(clip);
                    }
                }
            });
        }

        @JavascriptInterface
        public void showToast(final String msg) {
            showToastOnUi(msg);
        }

        @JavascriptInterface
        public void pinToHomeScreen() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    requestHomeScreenShortcut();
                }
            });
        }
    }

    private void copyPdfToMediaStoreDownloads(File sourceFile, String displayName) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return;
        }
        ContentResolver resolver = getContentResolver();
        ContentValues values = new ContentValues();
        values.put(MediaStore.Downloads.DISPLAY_NAME, displayName);
        values.put(MediaStore.Downloads.MIME_TYPE, "application/pdf");
        values.put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + File.separator + "PraiaPedidos");

        Uri inserted = null;
        try {
            inserted = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values);
            if (inserted == null) {
                return;
            }
            OutputStream out = null;
            FileInputStream in = null;
            try {
                out = resolver.openOutputStream(inserted);
                in = new FileInputStream(sourceFile);
                if (out != null) {
                    byte[] buffer = new byte[8192];
                    int len;
                    while ((len = in.read(buffer)) != -1) {
                        out.write(buffer, 0, len);
                    }
                    out.flush();
                }
            } finally {
                if (in != null) {
                    try {
                        in.close();
                    } catch (IOException ignored) {
                    }
                }
                if (out != null) {
                    try {
                        out.close();
                    } catch (IOException ignored) {
                    }
                }
            }
        } catch (Exception ignored) {
            if (inserted != null) {
                try {
                    resolver.delete(inserted, null, null);
                } catch (Exception ignored2) {
                }
            }
        }
    }

    private static String sanitizePdfFilename(String raw) {
        String name = (raw != null) ? raw.trim() : "";
        name = name.replaceAll("[^a-zA-Z0-9._-]", "_");
        while (name.contains("..")) {
            name = name.replace("..", "_");
        }
        if (name.isEmpty() || ".".equals(name) || "_".equals(name)) {
            name = "fechamento-praia-pedidos.pdf";
        }
        if (!name.toLowerCase(Locale.US).endsWith(".pdf")) {
            name = name + ".pdf";
        }
        if (name.length() > 120) {
            name = name.substring(0, 116) + ".pdf";
        }
        return name;
    }

    /**
     * Gerador de relatório de fechamento de expediente em PDF A4 (595x842 pt) com paginação automática.
     */
    private static final class PdfReportGenerator {

        private static final int PAGE_WIDTH = 595;
        private static final int PAGE_HEIGHT = 842;
        private static final float MARGIN = 36f;
        private static final float CONTENT_WIDTH = PAGE_WIDTH - (MARGIN * 2f);
        private static final float FOOTER_Y = PAGE_HEIGHT - 28f;
        private static final float MAX_CONTENT_Y = PAGE_HEIGHT - 54f;

        private static final int COLOR_OCEAN_DARK = Color.rgb(12, 74, 110);    // #0C4A6E
        private static final int COLOR_OCEAN_MID = Color.rgb(2, 132, 199);     // #0284C7
        private static final int COLOR_SLATE_DARK = Color.rgb(15, 23, 42);     // #0F172A
        private static final int COLOR_SLATE_MUTED = Color.rgb(100, 116, 139); // #64748B
        private static final int COLOR_BORDER = Color.rgb(226, 232, 240);      // #E2E8F0
        private static final int COLOR_BG_LIGHT = Color.rgb(248, 250, 252);    // #F8FAFC
        private static final int COLOR_BG_CARD = Color.rgb(240, 249, 255);     // #F0F9FF
        private static final int COLOR_GREEN = Color.rgb(5, 150, 105);         // #059669
        private static final int COLOR_RED = Color.rgb(220, 38, 38);           // #DC2626

        private final PdfDocument document;
        private final String storeName;
        private final String dateLabel;
        private PdfDocument.Page currentPage;
        private Canvas canvas;
        private int pageNumber = 0;
        private float cursorY = 0f;

        private final Paint paintFill = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint paintStroke = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint paintText = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint paintTextBold = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint paintTextRight = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint paintTextBoldRight = new Paint(Paint.ANTI_ALIAS_FLAG);

        private PdfReportGenerator(String storeName, String dateLabel) {
            this.document = new PdfDocument();
            this.storeName = storeName;
            this.dateLabel = dateLabel;

            paintStroke.setStyle(Paint.Style.STROKE);
            paintStroke.setStrokeWidth(0.8f);
            paintStroke.setColor(COLOR_BORDER);

            paintText.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.NORMAL));
            paintText.setColor(COLOR_SLATE_DARK);
            paintText.setTextSize(9.5f);

            paintTextBold.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD));
            paintTextBold.setColor(COLOR_SLATE_DARK);
            paintTextBold.setTextSize(9.5f);

            paintTextRight.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.NORMAL));
            paintTextRight.setColor(COLOR_SLATE_DARK);
            paintTextRight.setTextSize(9.5f);
            paintTextRight.setTextAlign(Paint.Align.RIGHT);

            paintTextBoldRight.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD));
            paintTextBoldRight.setColor(COLOR_SLATE_DARK);
            paintTextBoldRight.setTextSize(9.5f);
            paintTextBoldRight.setTextAlign(Paint.Align.RIGHT);
        }

        static void generate(File outputFile, JSONObject report) throws IOException {
            String store = report.optString("storeName", "Praia Pedidos");
            if (store.trim().isEmpty()) {
                store = "Praia Pedidos";
            }
            String date = report.optString("dateLabel", "");

            PdfReportGenerator gen = new PdfReportGenerator(store, date);
            try {
                gen.renderReport(report);
                gen.finishCurrentPage();

                FileOutputStream fos = null;
                try {
                    fos = new FileOutputStream(outputFile);
                    gen.document.writeTo(fos);
                    fos.flush();
                } finally {
                    if (fos != null) {
                        fos.close();
                    }
                }
            } finally {
                gen.document.close();
            }
        }

        private void renderReport(JSONObject report) {
            startNewPage(true);

            double grossRevenue = report.optDouble("grossRevenue", 0.0);
            int orderCount = report.optInt("orderCount", 0);
            double avgTicket = report.optDouble("avgTicket", 0.0);
            double totalExpenses = report.optDouble("totalExpenses", 0.0);
            double netProfit = report.optDouble("netProfit", grossRevenue - totalExpenses);

            // Grade de resumo financeiro (KPIs)
            drawKpiGrid(grossRevenue, orderCount, avgTicket, totalExpenses, netProfit);

            // Formas de Pagamento
            JSONArray payments = report.optJSONArray("payments");
            if (payments != null && payments.length() > 0) {
                drawSectionHeader("Formas de Pagamento");
                drawTableHeader(
                        new String[]{"Forma de Pagamento", "Pedidos", "Total"},
                        new float[]{MARGIN + 8f, MARGIN + CONTENT_WIDTH - 130f, MARGIN + CONTENT_WIDTH - 8f},
                        new boolean[]{false, true, true}
                );
                for (int i = 0; i < payments.length(); i++) {
                    JSONObject p = payments.optJSONObject(i);
                    if (p == null) {
                        continue;
                    }
                    ensureSpace(22f, "Formas de Pagamento (cont.)");
                    String label = p.optString("label", "Outro");
                    int count = p.optInt("count", 0);
                    double amount = p.optDouble("amount", 0.0);
                    drawTableRow(
                            i % 2 == 1,
                            new String[]{truncate(label, 38), String.valueOf(count), formatBRL(amount)},
                            new float[]{MARGIN + 8f, MARGIN + CONTENT_WIDTH - 130f, MARGIN + CONTENT_WIDTH - 8f},
                            new boolean[]{false, true, true},
                            COLOR_SLATE_DARK
                    );
                }
                cursorY += 12f;
            }

            // Itens Mais Vendidos
            JSONArray topItems = report.optJSONArray("topItems");
            if (topItems != null && topItems.length() > 0) {
                drawSectionHeader("Itens Mais Vendidos");
                drawTableHeader(
                        new String[]{"Produto / Item", "Qtd.", "Total Vendido"},
                        new float[]{MARGIN + 8f, MARGIN + CONTENT_WIDTH - 130f, MARGIN + CONTENT_WIDTH - 8f},
                        new boolean[]{false, true, true}
                );
                for (int i = 0; i < topItems.length(); i++) {
                    JSONObject item = topItems.optJSONObject(i);
                    if (item == null) {
                        continue;
                    }
                    ensureSpace(22f, "Itens Mais Vendidos (cont.)");
                    String name = item.optString("name", "Item");
                    int qty = item.optInt("qty", 0);
                    double total = item.optDouble("total", 0.0);
                    drawTableRow(
                            i % 2 == 1,
                            new String[]{truncate(name, 42), String.valueOf(qty), formatBRL(total)},
                            new float[]{MARGIN + 8f, MARGIN + CONTENT_WIDTH - 130f, MARGIN + CONTENT_WIDTH - 8f},
                            new boolean[]{false, true, true},
                            COLOR_SLATE_DARK
                    );
                }
                cursorY += 12f;
            }

            // Despesas / Sangrias
            JSONArray expenses = report.optJSONArray("expenses");
            if (expenses != null && expenses.length() > 0) {
                drawSectionHeader("Despesas e Sangrias");
                drawTableHeader(
                        new String[]{"Descrição", "Valor"},
                        new float[]{MARGIN + 8f, MARGIN + CONTENT_WIDTH - 8f},
                        new boolean[]{false, true}
                );
                for (int i = 0; i < expenses.length(); i++) {
                    JSONObject exp = expenses.optJSONObject(i);
                    if (exp == null) {
                        continue;
                    }
                    ensureSpace(22f, "Despesas e Sangrias (cont.)");
                    String desc = exp.optString("desc", "Despesa");
                    double amount = exp.optDouble("amount", 0.0);
                    drawTableRow(
                            i % 2 == 1,
                            new String[]{truncate(desc, 54), "- " + formatBRL(amount)},
                            new float[]{MARGIN + 8f, MARGIN + CONTENT_WIDTH - 8f},
                            new boolean[]{false, true},
                            COLOR_RED
                    );
                }
                cursorY += 12f;
            }

            // Pedidos do Expediente
            JSONArray orders = report.optJSONArray("orders");
            if (orders != null && orders.length() > 0) {
                drawSectionHeader("Detalhamento de Pedidos (" + orders.length() + ")");
                drawOrdersHeader();
                for (int i = 0; i < orders.length(); i++) {
                    JSONObject ord = orders.optJSONObject(i);
                    if (ord == null) {
                        continue;
                    }
                    if (cursorY + 22f > MAX_CONTENT_Y) {
                        startNewPage(false);
                        drawSectionHeader("Detalhamento de Pedidos (continuação)");
                        drawOrdersHeader();
                    }
                    String num = ord.optString("number", String.valueOf(i + 1));
                    if (!num.startsWith("#")) {
                        num = "#" + num;
                    }
                    String time = ord.optString("time", "--:--");
                    String customer = ord.optString("customer", "Cliente");
                    String payment = ord.optString("payment", "-");
                    double total = ord.optDouble("total", 0.0);

                    drawTableRow(
                            i % 2 == 1,
                            new String[]{
                                    truncate(num, 8),
                                    truncate(time, 8),
                                    truncate(customer, 26),
                                    truncate(payment, 16),
                                    formatBRL(total)
                            },
                            new float[]{
                                    MARGIN + 6f,
                                    MARGIN + 58f,
                                    MARGIN + 112f,
                                    MARGIN + CONTENT_WIDTH - 110f,
                                    MARGIN + CONTENT_WIDTH - 6f
                            },
                            new boolean[]{false, false, false, false, true},
                            COLOR_SLATE_DARK
                    );
                }
            }
        }

        private void drawOrdersHeader() {
            drawTableHeader(
                    new String[]{"Pedido", "Hora", "Cliente / Guarda-sol", "Pagamento", "Total"},
                    new float[]{
                            MARGIN + 6f,
                            MARGIN + 58f,
                            MARGIN + 112f,
                            MARGIN + CONTENT_WIDTH - 110f,
                            MARGIN + CONTENT_WIDTH - 6f
                    },
                    new boolean[]{false, false, false, false, true}
            );
        }

        private void startNewPage(boolean isFirstPage) {
            finishCurrentPage();
            pageNumber++;
            PdfDocument.PageInfo info = new PdfDocument.PageInfo.Builder(PAGE_WIDTH, PAGE_HEIGHT, pageNumber).create();
            currentPage = document.startPage(info);
            canvas = currentPage.getCanvas();

            if (isFirstPage) {
                // Cabeçalho completo oceano
                paintFill.setColor(COLOR_OCEAN_DARK);
                canvas.drawRect(0f, 0f, PAGE_WIDTH, 92f, paintFill);

                paintFill.setColor(COLOR_OCEAN_MID);
                canvas.drawRect(0f, 88f, PAGE_WIDTH, 92f, paintFill);

                Paint titlePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
                titlePaint.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD));
                titlePaint.setColor(Color.WHITE);
                titlePaint.setTextSize(19f);
                canvas.drawText(truncate(storeName, 40), MARGIN, 40f, titlePaint);

                Paint subPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
                subPaint.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.NORMAL));
                subPaint.setColor(Color.rgb(186, 230, 253));
                subPaint.setTextSize(10.5f);
                canvas.drawText("Relatório de Fechamento de Expediente", MARGIN, 60f, subPaint);

                if (dateLabel != null && !dateLabel.trim().isEmpty()) {
                    Paint datePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
                    datePaint.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD));
                    datePaint.setColor(Color.WHITE);
                    datePaint.setTextSize(10f);
                    datePaint.setTextAlign(Paint.Align.RIGHT);
                    canvas.drawText(truncate(dateLabel, 34), PAGE_WIDTH - MARGIN, 42f, datePaint);
                }

                cursorY = 110f;
            } else {
                // Cabeçalho compacto para páginas seguintes
                paintFill.setColor(COLOR_OCEAN_DARK);
                canvas.drawRect(0f, 0f, PAGE_WIDTH, 42f, paintFill);

                Paint headerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
                headerPaint.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD));
                headerPaint.setColor(Color.WHITE);
                headerPaint.setTextSize(11f);
                canvas.drawText(truncate(storeName, 36) + " — Fechamento", MARGIN, 26f, headerPaint);

                if (dateLabel != null && !dateLabel.trim().isEmpty()) {
                    Paint rightPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
                    rightPaint.setColor(Color.rgb(186, 230, 253));
                    rightPaint.setTextSize(9.5f);
                    rightPaint.setTextAlign(Paint.Align.RIGHT);
                    canvas.drawText(truncate(dateLabel, 30), PAGE_WIDTH - MARGIN, 26f, rightPaint);
                }

                cursorY = 60f;
            }
        }

        private void finishCurrentPage() {
            if (currentPage == null) {
                return;
            }
            // Rodapé com linha separadora e paginação
            paintStroke.setColor(COLOR_BORDER);
            canvas.drawLine(MARGIN, FOOTER_Y - 12f, PAGE_WIDTH - MARGIN, FOOTER_Y - 12f, paintStroke);

            Paint footerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            footerPaint.setColor(COLOR_SLATE_MUTED);
            footerPaint.setTextSize(8.5f);
            canvas.drawText("Gerado por Praia Pedidos", MARGIN, FOOTER_Y, footerPaint);

            Paint pagePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            pagePaint.setColor(COLOR_SLATE_MUTED);
            pagePaint.setTextSize(8.5f);
            pagePaint.setTextAlign(Paint.Align.RIGHT);
            canvas.drawText("Página " + pageNumber, PAGE_WIDTH - MARGIN, FOOTER_Y, pagePaint);

            document.finishPage(currentPage);
            currentPage = null;
            canvas = null;
        }

        private void ensureSpace(float neededHeight, String continuationTitle) {
            if (cursorY + neededHeight > MAX_CONTENT_Y) {
                startNewPage(false);
                if (continuationTitle != null && !continuationTitle.isEmpty()) {
                    drawSectionHeader(continuationTitle);
                }
            }
        }

        private void drawKpiGrid(double grossRevenue, int orderCount, double avgTicket, double totalExpenses, double netProfit) {
            float gap = 10f;
            float col3W = (CONTENT_WIDTH - (gap * 2f)) / 3f;
            float cardH = 54f;

            // Linha 1: Faturamento Bruto | Pedidos | Ticket Médio
            drawKpiCard(MARGIN, cursorY, col3W, cardH, "FATURAMENTO BRUTO", formatBRL(grossRevenue), COLOR_OCEAN_DARK, COLOR_BG_CARD);
            drawKpiCard(MARGIN + col3W + gap, cursorY, col3W, cardH, "TOTAL DE PEDIDOS", String.valueOf(orderCount), COLOR_SLATE_DARK, COLOR_BG_LIGHT);
            drawKpiCard(MARGIN + (col3W + gap) * 2f, cursorY, col3W, cardH, "TICKET MÉDIO", formatBRL(avgTicket), COLOR_OCEAN_MID, COLOR_BG_LIGHT);

            cursorY += cardH + gap;

            // Linha 2: Despesas | Lucro Líquido
            float col2W = (CONTENT_WIDTH - gap) / 2f;
            int profitColor = netProfit >= 0 ? COLOR_GREEN : COLOR_RED;
            int profitBg = netProfit >= 0 ? Color.rgb(236, 253, 245) : Color.rgb(254, 242, 242);

            drawKpiCard(MARGIN, cursorY, col2W, cardH, "DESPESAS / SANGRIAS", formatBRL(totalExpenses), COLOR_RED, COLOR_BG_LIGHT);
            drawKpiCard(MARGIN + col2W + gap, cursorY, col2W, cardH, "LUCRO LÍQUIDO", formatBRL(netProfit), profitColor, profitBg);

            cursorY += cardH + 20f;
        }

        private void drawKpiCard(float x, float y, float w, float h, String label, String value, int valueColor, int bgColor) {
            RectF rect = new RectF(x, y, x + w, y + h);
            paintFill.setColor(bgColor);
            canvas.drawRoundRect(rect, 6f, 6f, paintFill);
            paintStroke.setColor(COLOR_BORDER);
            canvas.drawRoundRect(rect, 6f, 6f, paintStroke);

            Paint lblPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            lblPaint.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD));
            lblPaint.setColor(COLOR_SLATE_MUTED);
            lblPaint.setTextSize(7.5f);
            canvas.drawText(label, x + 10f, y + 18f, lblPaint);

            Paint valPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            valPaint.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD));
            valPaint.setColor(valueColor);
            valPaint.setTextSize(14f);
            canvas.drawText(value, x + 10f, y + 40f, valPaint);
        }

        private void drawSectionHeader(String title) {
            if (cursorY + 46f > MAX_CONTENT_Y) {
                startNewPage(false);
            }
            paintFill.setColor(COLOR_OCEAN_MID);
            canvas.drawRect(MARGIN, cursorY, MARGIN + 3.5f, cursorY + 14f, paintFill);

            Paint secPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            secPaint.setTypeface(Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD));
            secPaint.setColor(COLOR_OCEAN_DARK);
            secPaint.setTextSize(11.5f);
            canvas.drawText(title, MARGIN + 10f, cursorY + 11.5f, secPaint);

            cursorY += 20f;
        }

        private void drawTableHeader(String[] headers, float[] xPositions, boolean[] rightAlign) {
            float rowH = 22f;
            paintFill.setColor(Color.rgb(224, 242, 254)); // #E0F2FE
            canvas.drawRect(MARGIN, cursorY, MARGIN + CONTENT_WIDTH, cursorY + rowH, paintFill);
            paintStroke.setColor(COLOR_BORDER);
            canvas.drawLine(MARGIN, cursorY + rowH, MARGIN + CONTENT_WIDTH, cursorY + rowH, paintStroke);

            float textY = cursorY + 14.5f;
            for (int i = 0; i < headers.length; i++) {
                Paint p = rightAlign[i] ? paintTextBoldRight : paintTextBold;
                p.setColor(COLOR_OCEAN_DARK);
                p.setTextSize(8.8f);
                canvas.drawText(headers[i], xPositions[i], textY, p);
            }
            cursorY += rowH;
        }

        private void drawTableRow(boolean zebra, String[] values, float[] xPositions, boolean[] rightAlign, int lastColColor) {
            float rowH = 20f;
            if (zebra) {
                paintFill.setColor(COLOR_BG_LIGHT);
                canvas.drawRect(MARGIN, cursorY, MARGIN + CONTENT_WIDTH, cursorY + rowH, paintFill);
            }
            paintStroke.setColor(COLOR_BORDER);
            canvas.drawLine(MARGIN, cursorY + rowH, MARGIN + CONTENT_WIDTH, cursorY + rowH, paintStroke);

            float textY = cursorY + 13.5f;
            for (int i = 0; i < values.length; i++) {
                boolean isLast = (i == values.length - 1);
                Paint p;
                if (isLast) {
                    p = rightAlign[i] ? paintTextBoldRight : paintTextBold;
                    p.setColor(lastColColor);
                } else {
                    p = rightAlign[i] ? paintTextRight : paintText;
                    p.setColor(COLOR_SLATE_DARK);
                }
                p.setTextSize(9f);
                canvas.drawText(values[i] != null ? values[i] : "", xPositions[i], textY, p);
            }
            cursorY += rowH;
        }

        private static String formatBRL(double value) {
            DecimalFormatSymbols symbols = new DecimalFormatSymbols(new Locale("pt", "BR"));
            symbols.setDecimalSeparator(',');
            symbols.setGroupingSeparator('.');
            DecimalFormat df = new DecimalFormat("#,##0.00", symbols);
            if (value < 0) {
                return "-R$ " + df.format(Math.abs(value));
            }
            return "R$ " + df.format(value);
        }

        private static String truncate(String text, int maxLen) {
            if (text == null) {
                return "";
            }
            String clean = text.replace('\n', ' ').replace('\r', ' ').trim();
            if (clean.length() <= maxLen) {
                return clean;
            }
            return clean.substring(0, Math.max(0, maxLen - 1)) + "…";
        }
    }
}
