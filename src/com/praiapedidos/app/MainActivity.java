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
import android.content.pm.PackageInfo;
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
import android.provider.Settings;
import android.speech.RecognitionListener;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;
import android.speech.tts.TextToSpeech;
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

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.net.URLEncoder;
import java.net.UnknownHostException;
import java.nio.charset.StandardCharsets;
import java.text.DecimalFormat;
import java.text.DecimalFormatSymbols;
import java.util.ArrayList;
import java.util.Locale;

/**
 * Activity principal do aplicativo Praia Pedidos.
 * Hospeda a interface mobile-first em WebView e expõe recursos nativos via AndroidBridge.
 */
public class MainActivity extends Activity {

    private static final String PREFS_NAME = "praia_pedidos_v1";
    private static final String PREFS_KEY_STATE = "app_state";
    private static final String PREFS_KEY_AI_API_KEY = "ai_api_key";
    private static final String APP_URL = "file:///android_asset/index.html";
    private static final String APP_VERSION_NAME = "1.2.1";
    private static final String UPDATE_APK_FILENAME = "praia-pedidos-update.apk";

    private static final int REQ_CODE_LOCATION = 1001;
    private static final int REQ_CODE_PICK_CONTACT = 1002;
    private static final int REQ_CODE_AUDIO = 1003;
    private static final int REQ_VOICE_INPUT = 1004;
    private static final int UPDATE_HTTP_TIMEOUT_MS = 10000;
    private static final int UPDATE_MAX_REDIRECTS = 5;
    private static final int UPDATE_JSON_MAX_BYTES = 262144;
    private static final int AI_CONNECT_TIMEOUT_MS = 15000;
    private static final int AI_READ_TIMEOUT_MS = 30000;
    private static final int AI_RESPONSE_MAX_BYTES = 524288;
    private static final String GEMINI_MODEL_PRIMARY = "gemini-2.5-flash";
    private static final String GEMINI_MODEL_FALLBACK = "gemini-2.0-flash";

    private static final long GPS_TIMEOUT_MS = 30000L;
    private static final long GPS_MIN_TIME_MS = 500L;
    private static final float GPS_MIN_DISTANCE_M = 0f;
    private static final int GPS_MAX_WINDOW_SAMPLES = 12;
    private static final int GPS_AUTO_LOCK_MIN_SAMPLES = 5;
    private static final float GPS_AUTO_LOCK_ACCURACY_M = 3.5f;
    private static final float GPS_OUTLIER_BASELINE_M = 12f;
    private static final float GPS_OUTLIER_REJECT_M = 18f;

    private WebView webView;
    private Handler mainHandler;
    private LocationManager locationManager;
    private LocationListener gpsLocationListener;
    private LocationListener networkLocationListener;
    private Runnable gpsTimeoutRunnable;
    private Location fallbackBestLocation;
    private boolean gpsRequestInProgress = false;
    private boolean pendingGpsAfterPermission = false;

    // Acumulador GNSS de alta precisão (média ponderada por inverso da variância)
    private int sampleCount = 0;
    private double sumW = 0.0;
    private double sumLatW = 0.0;
    private double sumLngW = 0.0;
    private float bestAccuracy = Float.MAX_VALUE;
    private boolean hasSatFix = false;
    private final double[] satLatWindow = new double[GPS_MAX_WINDOW_SAMPLES];
    private final double[] satLngWindow = new double[GPS_MAX_WINDOW_SAMPLES];
    private final double[] satWeightWindow = new double[GPS_MAX_WINDOW_SAMPLES];
    private int satWindowCursor = 0;
    private int satWindowCount = 0;
    private double lastFusedLat = 0.0;
    private double lastFusedLng = 0.0;
    private float lastReportedAccuracy = Float.MAX_VALUE;
    private boolean hasAnyLiveFix = false;

    // Controle de download OTA
    private volatile boolean updateDownloadInProgress = false;

    // Parceiro IA por Voz (Reconhecimento + Síntese TTS)
    private SpeechRecognizer speechRecognizer;
    private boolean voiceListening = false;
    private boolean pendingVoiceAfterPermission = false;
    private TextToSpeech tts;
    private volatile boolean ttsReady = false;
    private String pendingTtsText = null;

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        mainHandler = new Handler(Looper.getMainLooper());
        locationManager = (LocationManager) getSystemService(Context.LOCATION_SERVICE);
        initTextToSpeech();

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
        destroySpeechRecognizer();
        shutdownTextToSpeech();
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
        } else if (requestCode == REQ_CODE_AUDIO) {
            boolean granted = grantResults != null
                    && grantResults.length > 0
                    && grantResults[0] == PackageManager.PERMISSION_GRANTED;
            if (granted && pendingVoiceAfterPermission) {
                pendingVoiceAfterPermission = false;
                startNativeVoiceRecognition();
            } else {
                pendingVoiceAfterPermission = false;
                sendVoiceState("error", "Permissão de microfone negada pelo usuário.");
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
        } else if (requestCode == REQ_VOICE_INPUT) {
            voiceListening = false;
            if (resultCode == RESULT_OK && data != null) {
                ArrayList<String> matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS);
                if (matches != null && !matches.isEmpty()) {
                    String first = matches.get(0);
                    if (first != null && !first.trim().isEmpty()) {
                        sendVoiceResult(first.trim());
                    }
                }
            }
            sendVoiceState("idle", "");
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

    private void sendGpsResult(double lat, double lng, float accuracy, String provider, int samples, boolean isLocked) {
        String safeProvider = (provider != null && !provider.isEmpty()) ? provider : "unknown";
        float safeAccuracy = (Float.isNaN(accuracy) || Float.isInfinite(accuracy) || accuracy <= 0f) ? 999f : accuracy;
        String js = String.format(
                Locale.US,
                "if (typeof window.onNativeGpsResult === 'function') { window.onNativeGpsResult(%.7f, %.7f, %.2f, %s, %d, %s); }",
                lat,
                lng,
                safeAccuracy,
                JSONObject.quote(safeProvider),
                samples,
                isLocked ? "true" : "false"
        );
        dispatchJs(js);
    }

    private void sendGpsLocationFallback(Location loc, boolean isLocked) {
        if (loc == null) {
            sendGpsError("Coordenadas indisponíveis.");
            return;
        }
        String provider = loc.getProvider() != null ? loc.getProvider() : "unknown";
        sendGpsResult(loc.getLatitude(), loc.getLongitude(), loc.getAccuracy(), provider, 0, isLocked);
    }

    private void sendGpsError(String message) {
        String safeMsg = (message != null && !message.isEmpty()) ? message : "Erro ao obter localização GPS.";
        String js = "if (typeof window.onNativeGpsError === 'function') { window.onNativeGpsError("
                + JSONObject.quote(safeMsg) + "); }";
        dispatchJs(js);
    }

    private void resetGnssAccumulator() {
        sampleCount = 0;
        sumW = 0.0;
        sumLatW = 0.0;
        sumLngW = 0.0;
        bestAccuracy = Float.MAX_VALUE;
        hasSatFix = false;
        satWindowCursor = 0;
        satWindowCount = 0;
        lastFusedLat = 0.0;
        lastFusedLng = 0.0;
        lastReportedAccuracy = Float.MAX_VALUE;
        hasAnyLiveFix = false;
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
        resetGnssAccumulator();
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

        if (!gpsEnabled && !networkEnabled) {
            gpsRequestInProgress = false;
            if (fallbackBestLocation != null) {
                sendGpsLocationFallback(fallbackBestLocation, true);
            } else {
                sendGpsError("Localização/GPS desativado. Ative o GPS do aparelho e tente novamente.");
            }
            return;
        }

        gpsLocationListener = new LocationListener() {
            @Override
            public void onLocationChanged(Location location) {
                if (!gpsRequestInProgress || location == null) {
                    return;
                }
                handleSatelliteFix(location);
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

        networkLocationListener = new LocationListener() {
            @Override
            public void onLocationChanged(Location location) {
                if (!gpsRequestInProgress || location == null || hasSatFix) {
                    return;
                }
                fallbackBestLocation = pickBetterLocation(location, fallbackBestLocation);
                hasAnyLiveFix = true;
                sendGpsResult(
                        location.getLatitude(),
                        location.getLongitude(),
                        location.getAccuracy(),
                        LocationManager.NETWORK_PROVIDER,
                        0,
                        false
                );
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
                        LocationManager.GPS_PROVIDER,
                        GPS_MIN_TIME_MS,
                        GPS_MIN_DISTANCE_M,
                        gpsLocationListener,
                        Looper.getMainLooper()
                );
            }
            if (networkEnabled) {
                locationManager.requestLocationUpdates(
                        LocationManager.NETWORK_PROVIDER,
                        1000L,
                        0f,
                        networkLocationListener,
                        Looper.getMainLooper()
                );
            }
        } catch (Exception e) {
            stopGpsUpdates();
            if (fallbackBestLocation != null) {
                sendGpsLocationFallback(fallbackBestLocation, true);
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
                boolean lockedSat = hasSatFix && sampleCount > 0;
                double finalLat = lastFusedLat;
                double finalLng = lastFusedLng;
                float finalAcc = lastReportedAccuracy;
                int finalSamples = sampleCount;
                Location bestFallback = fallbackBestLocation;

                stopGpsUpdates();

                if (lockedSat) {
                    sendGpsResult(finalLat, finalLng, finalAcc, LocationManager.GPS_PROVIDER, finalSamples, true);
                } else if (bestFallback != null) {
                    sendGpsLocationFallback(bestFallback, true);
                } else {
                    sendGpsError("Tempo esgotado (30s) ao buscar sinal de GPS. Tente em área aberta.");
                }
            }
        };
        mainHandler.postDelayed(gpsTimeoutRunnable, GPS_TIMEOUT_MS);
    }

    private void handleSatelliteFix(Location location) {
        if (!hasSatFix) {
            hasSatFix = true;
            removeNetworkListenerOnly();
        }

        float rawAcc = (location.hasAccuracy() && location.getAccuracy() > 0f) ? location.getAccuracy() : 25f;

        // Filtro anti-degradação: descarta outlier > 18m quando já possuímos leitura melhor que 12m
        if (bestAccuracy < GPS_OUTLIER_BASELINE_M && rawAcc > GPS_OUTLIER_REJECT_M) {
            return;
        }

        double accForWeight = Math.max(1.5d, (double) rawAcc);
        double w = 1.0d / (accForWeight * accForWeight);

        satLatWindow[satWindowCursor] = location.getLatitude();
        satLngWindow[satWindowCursor] = location.getLongitude();
        satWeightWindow[satWindowCursor] = w;
        satWindowCursor = (satWindowCursor + 1) % GPS_MAX_WINDOW_SAMPLES;
        if (satWindowCount < GPS_MAX_WINDOW_SAMPLES) {
            satWindowCount++;
        }
        sampleCount++;

        double newSumW = 0.0;
        double newSumLatW = 0.0;
        double newSumLngW = 0.0;
        for (int i = 0; i < satWindowCount; i++) {
            double wi = satWeightWindow[i];
            newSumW += wi;
            newSumLatW += satLatWindow[i] * wi;
            newSumLngW += satLngWindow[i] * wi;
        }
        sumW = newSumW;
        sumLatW = newSumLatW;
        sumLngW = newSumLngW;

        if (rawAcc < bestAccuracy) {
            bestAccuracy = rawAcc;
        }

        double fusedLat = (sumW > 0.0) ? (sumLatW / sumW) : location.getLatitude();
        double fusedLng = (sumW > 0.0) ? (sumLngW / sumW) : location.getLongitude();
        float combinedAccuracy = Math.min(
                bestAccuracy,
                Math.max(1.5f, (float) (rawAcc / Math.sqrt(Math.min(sampleCount, 4))))
        );

        lastFusedLat = fusedLat;
        lastFusedLng = fusedLng;
        lastReportedAccuracy = combinedAccuracy;
        hasAnyLiveFix = true;
        fallbackBestLocation = location;

        boolean autoLock = hasSatFix
                && sampleCount >= GPS_AUTO_LOCK_MIN_SAMPLES
                && bestAccuracy <= GPS_AUTO_LOCK_ACCURACY_M;

        if (autoLock) {
            int finalSamples = sampleCount;
            stopGpsUpdates();
            sendGpsResult(fusedLat, fusedLng, combinedAccuracy, LocationManager.GPS_PROVIDER, finalSamples, true);
        } else {
            sendGpsResult(fusedLat, fusedLng, combinedAccuracy, LocationManager.GPS_PROVIDER, sampleCount, false);
        }
    }

    private void finishGpsRefinementManually() {
        if (!gpsRequestInProgress) {
            stopGpsUpdates();
            return;
        }
        boolean lockedSat = hasSatFix && sampleCount > 0;
        double finalLat = lastFusedLat;
        double finalLng = lastFusedLng;
        float finalAcc = lastReportedAccuracy;
        int finalSamples = sampleCount;
        Location bestFallback = fallbackBestLocation;
        boolean hadLive = hasAnyLiveFix;

        stopGpsUpdates();

        if (lockedSat) {
            sendGpsResult(finalLat, finalLng, finalAcc, LocationManager.GPS_PROVIDER, finalSamples, true);
        } else if (hadLive && bestFallback != null) {
            sendGpsLocationFallback(bestFallback, true);
        } else if (bestFallback != null) {
            sendGpsLocationFallback(bestFallback, true);
        }
    }

    private void removeNetworkListenerOnly() {
        if (locationManager != null && networkLocationListener != null) {
            try {
                locationManager.removeUpdates(networkLocationListener);
            } catch (Exception ignored) {
            }
            networkLocationListener = null;
        }
    }

    private void stopGpsUpdates() {
        gpsRequestInProgress = false;
        if (gpsTimeoutRunnable != null) {
            mainHandler.removeCallbacks(gpsTimeoutRunnable);
            gpsTimeoutRunnable = null;
        }
        if (locationManager != null && gpsLocationListener != null) {
            try {
                locationManager.removeUpdates(gpsLocationListener);
            } catch (Exception ignored) {
            }
            gpsLocationListener = null;
        }
        removeNetworkListenerOnly();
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

    @SuppressWarnings("deprecation")
    private long getInstalledVersionCode() {
        try {
            PackageInfo info = getPackageManager().getPackageInfo(getPackageName(), 0);
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                return info.getLongVersionCode();
            }
            return info.versionCode;
        } catch (Exception e) {
            return 4L;
        }
    }

    private String getInstalledVersionName() {
        try {
            PackageInfo info = getPackageManager().getPackageInfo(getPackageName(), 0);
            if (info != null && info.versionName != null && !info.versionName.trim().isEmpty()) {
                return info.versionName.trim();
            }
        } catch (Exception ignored) {
        }
        return APP_VERSION_NAME;
    }

    private void sendUpdateCheckResult(JSONObject result) {
        String js = "if (typeof window.onNativeUpdateCheckResult === 'function') { window.onNativeUpdateCheckResult("
                + JSONObject.quote(result.toString()) + "); }";
        dispatchJs(js);
    }

    private void sendUpdateProgress(int pct, String statusText) {
        String safeStatus = statusText != null ? statusText : "";
        String js = "if (typeof window.onNativeUpdateProgress === 'function') { window.onNativeUpdateProgress("
                + pct + ", " + JSONObject.quote(safeStatus) + "); }";
        dispatchJs(js);
    }

    // =========================================================================
    // PARCEIRO IA POR VOZ: RECONHECIMENTO (STT), SÍNTESE (TTS) E GEMINI API
    // =========================================================================

    private void sendVoiceState(String state, String message) {
        String safeState = state != null ? state : "idle";
        String safeMessage = message != null ? message : "";
        String js = "if (typeof window.onNativeVoiceState === 'function') { window.onNativeVoiceState("
                + JSONObject.quote(safeState) + ", " + JSONObject.quote(safeMessage) + "); }";
        dispatchJs(js);
    }

    private void sendVoicePartial(String text) {
        String safeText = text != null ? text : "";
        String js = "if (typeof window.onNativeVoicePartial === 'function') { window.onNativeVoicePartial("
                + JSONObject.quote(safeText) + "); }";
        dispatchJs(js);
    }

    private void sendVoiceResult(String text) {
        String safeText = text != null ? text : "";
        String js = "if (typeof window.onNativeVoiceResult === 'function') { window.onNativeVoiceResult("
                + JSONObject.quote(safeText) + "); }";
        dispatchJs(js);
    }

    private void sendAiResponse(boolean ok, String payload) {
        String safePayload = payload != null ? payload : "";
        String js = "if (typeof window.onNativeAiResponse === 'function') { window.onNativeAiResponse("
                + (ok ? "true" : "false") + ", " + JSONObject.quote(safePayload) + "); }";
        dispatchJs(js);
    }

    private void initTextToSpeech() {
        try {
            tts = new TextToSpeech(this, new TextToSpeech.OnInitListener() {
                @Override
                public void onInit(int status) {
                    if (status == TextToSpeech.SUCCESS && tts != null) {
                        Locale ptBr = new Locale("pt", "BR");
                        int langResult = tts.setLanguage(ptBr);
                        if (langResult == TextToSpeech.LANG_MISSING_DATA
                                || langResult == TextToSpeech.LANG_NOT_SUPPORTED) {
                            tts.setLanguage(new Locale("pt"));
                        }
                        tts.setSpeechRate(1.08f);
                        ttsReady = true;
                        final String queued = pendingTtsText;
                        pendingTtsText = null;
                        if (queued != null && !queued.isEmpty() && mainHandler != null) {
                            mainHandler.post(new Runnable() {
                                @Override
                                public void run() {
                                    speakCleanText(queued);
                                }
                            });
                        }
                    } else {
                        ttsReady = false;
                    }
                }
            });
        } catch (Exception e) {
            ttsReady = false;
        }
    }

    private void speakCleanText(String cleanText) {
        if (cleanText == null || cleanText.isEmpty() || isFinishing() || isDestroyed()) {
            return;
        }
        if (tts != null && ttsReady) {
            try {
                tts.speak(cleanText, TextToSpeech.QUEUE_FLUSH, null, "praia_ia_" + System.currentTimeMillis());
            } catch (Exception ignored) {
            }
        } else {
            pendingTtsText = cleanText;
            if (tts == null) {
                initTextToSpeech();
            }
        }
    }

    private void stopTtsSpeaking() {
        pendingTtsText = null;
        if (tts != null) {
            try {
                tts.stop();
            } catch (Exception ignored) {
            }
        }
    }

    private void shutdownTextToSpeech() {
        pendingTtsText = null;
        ttsReady = false;
        if (tts != null) {
            try {
                tts.stop();
                tts.shutdown();
            } catch (Exception ignored) {
            }
            tts = null;
        }
    }

    private static String cleanTextForSpeech(String raw) {
        if (raw == null) {
            return "";
        }
        String text = raw;
        // Remove emojis (pares substitutos UTF-16 e blocos de símbolos/dingbats)
        text = text.replaceAll("[\\uD800-\\uDBFF][\\uDC00-\\uDFFF]", " ");
        text = text.replaceAll("[\\u2600-\\u27BF\\uFE0F\\u200D]", " ");
        // Remove marcações markdown excessivas
        text = text.replaceAll("[*#_`~]+", " ");
        text = text.replace('\r', ' ').replace('\n', ' ');
        text = text.replaceAll("\\s+", " ").trim();
        return text;
    }

    private boolean hasAudioPermission() {
        return checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
    }

    private Intent buildVoiceRecognizerIntent() {
        Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, "pt-BR");
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, "pt-BR");
        intent.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true);
        intent.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3);
        intent.putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, getPackageName());
        return intent;
    }

    private void launchFallbackVoiceIntent() {
        Intent fallbackIntent = buildVoiceRecognizerIntent();
        fallbackIntent.putExtra(RecognizerIntent.EXTRA_PROMPT, "Fale seu pedido ou comando...");
        try {
            voiceListening = true;
            sendVoiceState("listening", "Ouvindo...");
            startActivityForResult(fallbackIntent, REQ_VOICE_INPUT);
        } catch (ActivityNotFoundException e) {
            voiceListening = false;
            sendVoiceState("error", "Reconhecimento de voz indisponível neste aparelho.");
        } catch (Exception e) {
            voiceListening = false;
            sendVoiceState("error", "Não foi possível abrir o reconhecimento de voz.");
        }
    }

    private void startNativeVoiceRecognition() {
        if (isFinishing() || isDestroyed()) {
            return;
        }
        stopTtsSpeaking();

        if (!hasAudioPermission()) {
            pendingVoiceAfterPermission = true;
            requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, REQ_CODE_AUDIO);
            return;
        }

        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            launchFallbackVoiceIntent();
            return;
        }

        destroySpeechRecognizer();

        try {
            speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this);
            speechRecognizer.setRecognitionListener(new RecognitionListener() {
                @Override
                public void onReadyForSpeech(Bundle params) {
                    voiceListening = true;
                    sendVoiceState("listening", "Ouvindo...");
                }

                @Override
                public void onBeginningOfSpeech() {
                }

                @Override
                public void onRmsChanged(float rmsdB) {
                }

                @Override
                public void onBufferReceived(byte[] buffer) {
                }

                @Override
                public void onEndOfSpeech() {
                }

                @Override
                public void onError(int error) {
                    boolean wasActive = voiceListening;
                    voiceListening = false;
                    if (!wasActive && error == SpeechRecognizer.ERROR_CLIENT) {
                        return;
                    }
                    sendVoiceState("error", mapSpeechErrorToMessage(error));
                }

                @Override
                public void onResults(Bundle results) {
                    voiceListening = false;
                    ArrayList<String> matches = results != null
                            ? results.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION) : null;
                    if (matches != null && !matches.isEmpty()) {
                        String best = matches.get(0);
                        if (best != null && !best.trim().isEmpty()) {
                            sendVoiceResult(best.trim());
                            sendVoiceState("idle", "");
                            return;
                        }
                    }
                    sendVoiceState("error", "Não consegui entender. Tente falar novamente.");
                }

                @Override
                public void onPartialResults(Bundle partialResults) {
                    ArrayList<String> partial = partialResults != null
                            ? partialResults.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION) : null;
                    if (partial != null && !partial.isEmpty()) {
                        String text = partial.get(0);
                        if (text != null && !text.trim().isEmpty()) {
                            sendVoicePartial(text.trim());
                        }
                    }
                }

                @Override
                public void onEvent(int eventType, Bundle params) {
                }
            });

            voiceListening = true;
            speechRecognizer.startListening(buildVoiceRecognizerIntent());
        } catch (Exception e) {
            voiceListening = false;
            destroySpeechRecognizer();
            launchFallbackVoiceIntent();
        }
    }

    private void stopNativeVoiceRecognition() {
        voiceListening = false;
        if (speechRecognizer != null) {
            try {
                speechRecognizer.stopListening();
                speechRecognizer.cancel();
            } catch (Exception ignored) {
            }
        }
        sendVoiceState("idle", "");
    }

    private void destroySpeechRecognizer() {
        voiceListening = false;
        if (speechRecognizer != null) {
            try {
                speechRecognizer.cancel();
                speechRecognizer.destroy();
            } catch (Exception ignored) {
            }
            speechRecognizer = null;
        }
    }

    private static String mapSpeechErrorToMessage(int errorCode) {
        switch (errorCode) {
            case SpeechRecognizer.ERROR_AUDIO:
                return "Erro ao capturar áudio do microfone.";
            case SpeechRecognizer.ERROR_CLIENT:
                return "Erro interno no reconhecimento de voz.";
            case SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS:
                return "Permissão de microfone necessária.";
            case SpeechRecognizer.ERROR_NETWORK:
            case SpeechRecognizer.ERROR_NETWORK_TIMEOUT:
                return "Sem conexão para o serviço de voz.";
            case SpeechRecognizer.ERROR_NO_MATCH:
                return "Não consegui entender. Tente falar novamente.";
            case SpeechRecognizer.ERROR_RECOGNIZER_BUSY:
                return "Serviço de voz ocupado. Tente novamente.";
            case SpeechRecognizer.ERROR_SERVER:
                return "Erro no servidor de reconhecimento de voz.";
            case SpeechRecognizer.ERROR_SPEECH_TIMEOUT:
                return "Nenhuma fala detectada.";
            default:
                return "Não foi possível reconhecer a voz (código " + errorCode + ").";
        }
    }

    private static final class SimpleHttpResponse {
        final int statusCode;
        final String body;

        SimpleHttpResponse(int statusCode, String body) {
            this.statusCode = statusCode;
            this.body = body;
        }
    }

    private static JSONObject buildGeminiRequestBody(String systemPrompt, String historyJson, String userMessage) throws Exception {
        JSONObject root = new JSONObject();

        if (systemPrompt != null && !systemPrompt.trim().isEmpty()) {
            JSONObject sysPart = new JSONObject();
            sysPart.put("text", systemPrompt);
            JSONArray sysParts = new JSONArray();
            sysParts.put(sysPart);
            JSONObject sysInstruction = new JSONObject();
            sysInstruction.put("parts", sysParts);
            root.put("system_instruction", sysInstruction);
        }

        JSONArray contents = new JSONArray();
        if (historyJson != null && !historyJson.trim().isEmpty()) {
            try {
                JSONArray historyArr = new JSONArray(historyJson);
                for (int i = 0; i < historyArr.length(); i++) {
                    JSONObject item = historyArr.optJSONObject(i);
                    if (item == null) {
                        continue;
                    }
                    String rawRole = item.optString("role", item.optString("from", "user")).trim().toLowerCase(Locale.US);
                    String normalizedRole = ("model".equals(rawRole) || "assistant".equals(rawRole)
                            || "ai".equals(rawRole) || "bot".equals(rawRole)) ? "model" : "user";

                    JSONArray parts = item.optJSONArray("parts");
                    if (parts != null && parts.length() > 0) {
                        JSONObject msgObj = new JSONObject();
                        msgObj.put("role", normalizedRole);
                        msgObj.put("parts", parts);
                        contents.put(msgObj);
                    } else {
                        String text = item.optString("text", item.optString("content", item.optString("message", ""))).trim();
                        if (!text.isEmpty()) {
                            JSONObject partObj = new JSONObject();
                            partObj.put("text", text);
                            JSONArray pArr = new JSONArray();
                            pArr.put(partObj);
                            JSONObject msgObj = new JSONObject();
                            msgObj.put("role", normalizedRole);
                            msgObj.put("parts", pArr);
                            contents.put(msgObj);
                        }
                    }
                }
            } catch (Exception ignored) {
            }
        }

        String trimmedUserMsg = userMessage != null ? userMessage.trim() : "";
        if (!trimmedUserMsg.isEmpty()) {
            JSONObject userPart = new JSONObject();
            userPart.put("text", trimmedUserMsg);
            JSONArray userParts = new JSONArray();
            userParts.put(userPart);
            JSONObject userContent = new JSONObject();
            userContent.put("role", "user");
            userContent.put("parts", userParts);
            contents.put(userContent);
        }

        root.put("contents", contents);

        JSONObject genConfig = new JSONObject();
        genConfig.put("temperature", 0.35);
        genConfig.put("responseMimeType", "application/json");
        root.put("generationConfig", genConfig);

        return root;
    }

    private static SimpleHttpResponse postGeminiToModel(String modelName, String apiKey, byte[] payloadBytes) throws IOException {
        String encodedKey = URLEncoder.encode(apiKey, "UTF-8");
        String endpoint = "https://generativelanguage.googleapis.com/v1beta/models/"
                + modelName + ":generateContent?key=" + encodedKey;
        HttpURLConnection conn = null;
        OutputStream out = null;
        InputStream in = null;
        try {
            URL url = new URL(endpoint);
            conn = (HttpURLConnection) url.openConnection();
            conn.setRequestMethod("POST");
            conn.setConnectTimeout(AI_CONNECT_TIMEOUT_MS);
            conn.setReadTimeout(AI_READ_TIMEOUT_MS);
            conn.setDoOutput(true);
            conn.setUseCaches(false);
            conn.setRequestProperty("Content-Type", "application/json; charset=UTF-8");
            conn.setRequestProperty("Accept", "application/json");
            conn.setRequestProperty("User-Agent", "PraiaPedidos/" + APP_VERSION_NAME);
            conn.setFixedLengthStreamingMode(payloadBytes.length);

            out = conn.getOutputStream();
            out.write(payloadBytes);
            out.flush();
            out.close();
            out = null;

            int code = conn.getResponseCode();
            InputStream rawStream = (code >= 200 && code < 300) ? conn.getInputStream() : conn.getErrorStream();
            String body = "";
            if (rawStream != null) {
                in = new BufferedInputStream(rawStream);
                ByteArrayOutputStream baos = new ByteArrayOutputStream();
                byte[] buf = new byte[4096];
                int total = 0;
                int read;
                while ((read = in.read(buf)) != -1) {
                    total += read;
                    if (total > AI_RESPONSE_MAX_BYTES) {
                        throw new IOException("Resposta da IA excedeu o limite máximo permitido.");
                    }
                    baos.write(buf, 0, read);
                }
                body = new String(baos.toByteArray(), StandardCharsets.UTF_8);
            }
            return new SimpleHttpResponse(code, body);
        } finally {
            if (out != null) {
                try {
                    out.close();
                } catch (IOException ignored) {
                }
            }
            if (in != null) {
                try {
                    in.close();
                } catch (IOException ignored) {
                }
            }
            if (conn != null) {
                conn.disconnect();
            }
        }
    }

    private static String extractGeminiReplyText(String responseBody) throws Exception {
        JSONObject root = new JSONObject(responseBody);
        JSONArray candidates = root.optJSONArray("candidates");
        if (candidates == null || candidates.length() == 0) {
            throw new IOException("A IA não retornou nenhuma resposta.");
        }
        JSONObject firstCandidate = candidates.optJSONObject(0);
        if (firstCandidate == null) {
            throw new IOException("Resposta da IA inválida.");
        }
        JSONObject content = firstCandidate.optJSONObject("content");
        if (content == null) {
            throw new IOException("Resposta da IA sem conteúdo.");
        }
        JSONArray parts = content.optJSONArray("parts");
        if (parts == null || parts.length() == 0) {
            throw new IOException("Resposta da IA vazia.");
        }
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < parts.length(); i++) {
            JSONObject part = parts.optJSONObject(i);
            if (part != null) {
                String text = part.optString("text", "");
                if (!text.isEmpty()) {
                    sb.append(text);
                }
            }
        }
        String reply = sb.toString().trim();
        if (reply.isEmpty()) {
            throw new IOException("Texto de resposta da IA vazio.");
        }
        return reply;
    }

    private static String sanitizeSecret(String text, String secret) {
        if (text == null) {
            return "";
        }
        if (secret == null || secret.isEmpty()) {
            return text;
        }
        return text.replace(secret, "***");
    }

    private static String mapGeminiHttpError(int statusCode, String errorBody, String apiKey) {
        if (statusCode == 401 || statusCode == 403) {
            return "Chave da API Gemini inválida ou sem permissão (HTTP " + statusCode + ").";
        }
        if (statusCode == 429) {
            return "Limite de uso da API Gemini atingido. Aguarde alguns instantes e tente novamente.";
        }
        if (statusCode >= 500) {
            return "Serviço Gemini temporariamente indisponível (HTTP " + statusCode + ").";
        }
        if (errorBody != null && !errorBody.trim().isEmpty()) {
            try {
                JSONObject errRoot = new JSONObject(errorBody);
                JSONObject errObj = errRoot.optJSONObject("error");
                if (errObj != null) {
                    String apiMsg = errObj.optString("message", "").trim();
                    if (!apiMsg.isEmpty()) {
                        return "Erro Gemini (HTTP " + statusCode + "): " + sanitizeSecret(apiMsg, apiKey);
                    }
                }
            } catch (Exception ignored) {
            }
        }
        return "Falha ao consultar a IA Gemini (HTTP " + statusCode + ").";
    }

    private static boolean isSafeRepoToken(String token) {
        if (token == null || token.isEmpty() || token.length() > 100) {
            return false;
        }
        if (token.contains("..")) {
            return false;
        }
        for (int i = 0; i < token.length(); i++) {
            char c = token.charAt(i);
            boolean ok = (c >= 'a' && c <= 'z')
                    || (c >= 'A' && c <= 'Z')
                    || (c >= '0' && c <= '9')
                    || c == '.' || c == '_' || c == '-';
            if (!ok) {
                return false;
            }
        }
        return true;
    }

    private static boolean isAllowedUpdateUrl(String url) {
        if (url == null) {
            return false;
        }
        return url.startsWith("https://raw.githubusercontent.com/")
                || url.startsWith("https://github.com/")
                || url.startsWith("https://objects.githubusercontent.com/");
    }

    private static boolean isAllowedRedirectUrl(String url) {
        if (url == null) {
            return false;
        }
        return isAllowedUpdateUrl(url)
                || url.startsWith("https://release-assets.githubusercontent.com/");
    }

    private HttpURLConnection openUpdateConnection(String initialUrl, String userAgent) throws IOException {
        String currentUrl = initialUrl;
        for (int redirectCount = 0; redirectCount <= UPDATE_MAX_REDIRECTS; redirectCount++) {
            URL url = new URL(currentUrl);
            HttpURLConnection conn = (HttpURLConnection) url.openConnection();
            conn.setRequestMethod("GET");
            conn.setConnectTimeout(UPDATE_HTTP_TIMEOUT_MS);
            conn.setReadTimeout(UPDATE_HTTP_TIMEOUT_MS);
            conn.setUseCaches(false);
            conn.setInstanceFollowRedirects(false);
            conn.setRequestProperty("User-Agent", userAgent);
            conn.setRequestProperty("Cache-Control", "no-cache");

            int code = conn.getResponseCode();
            if (code == HttpURLConnection.HTTP_MOVED_PERM
                    || code == HttpURLConnection.HTTP_MOVED_TEMP
                    || code == HttpURLConnection.HTTP_SEE_OTHER
                    || code == 307
                    || code == 308) {
                String location = conn.getHeaderField("Location");
                conn.disconnect();
                if (location == null || !isAllowedRedirectUrl(location)) {
                    throw new IOException("Redirecionamento de atualização não autorizado.");
                }
                currentUrl = location;
                continue;
            }
            return conn;
        }
        throw new IOException("Muitos redirecionamentos ao baixar atualização.");
    }

    private static boolean isValidApkZipHeader(File file) {
        if (file == null || !file.exists() || file.length() < 64) {
            return false;
        }
        FileInputStream fis = null;
        try {
            fis = new FileInputStream(file);
            byte[] header = new byte[4];
            int read = fis.read(header);
            return read == 4
                    && header[0] == 0x50
                    && header[1] == 0x4B
                    && header[2] == 0x03
                    && header[3] == 0x04;
        } catch (IOException e) {
            return false;
        } finally {
            if (fis != null) {
                try {
                    fis.close();
                } catch (IOException ignored) {
                }
            }
        }
    }

    private void launchApkInstaller(final File apkFile) {
        runOnUiThread(new Runnable() {
            @Override
            public void run() {
                if (isFinishing() || isDestroyed()) {
                    return;
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                        && !getPackageManager().canRequestPackageInstalls()) {
                    sendUpdateProgress(100, "Permita instalar apps desconhecidos e toque novamente");
                    try {
                        Intent settingsIntent = new Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:" + getPackageName())
                        );
                        settingsIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                        startActivity(settingsIntent);
                    } catch (Exception e) {
                        showToastOnUi("Ative a instalação de apps desconhecidos nas configurações.");
                    }
                    return;
                }

                try {
                    Uri apkUri = PdfShareProvider.getUriForUpdate(apkFile.getName());
                    Intent installIntent = new Intent(Intent.ACTION_VIEW);
                    installIntent.setDataAndType(apkUri, "application/vnd.android.package-archive");
                    installIntent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
                    startActivity(installIntent);
                    sendUpdateProgress(100, "Instalador aberto! Confirme a atualização.");
                } catch (Exception e) {
                    showToastOnUi("Não foi possível abrir o instalador do APK.");
                    sendUpdateProgress(-1, "Erro ao abrir instalador: " + e.getMessage());
                }
            }
        });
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
                    resetGnssAccumulator();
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
        public void stopGpsRefinement() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    finishGpsRefinementManually();
                }
            });
        }

        @JavascriptInterface
        public String getAppVersion() {
            return getInstalledVersionName();
        }

        @JavascriptInterface
        public void checkForAppUpdate(final String repoOwner, final String repoName) {
            new Thread(new Runnable() {
                @Override
                public void run() {
                    String currentVersion = getInstalledVersionName();
                    long currentCode = getInstalledVersionCode();
                    JSONObject result = new JSONObject();
                    HttpURLConnection conn = null;
                    InputStream in = null;
                    try {
                        String owner = repoOwner != null ? repoOwner.trim() : "";
                        String repo = repoName != null ? repoName.trim() : "";
                        if (!isSafeRepoToken(owner) || !isSafeRepoToken(repo)) {
                            throw new IllegalArgumentException("Repositório de atualização inválido.");
                        }

                        String urlStr = "https://raw.githubusercontent.com/" + owner + "/" + repo + "/main/version.json";
                        conn = openUpdateConnection(urlStr, "PraiaPedidos/" + APP_VERSION_NAME);
                        int httpCode = conn.getResponseCode();
                        if (httpCode != HttpURLConnection.HTTP_OK) {
                            throw new IOException("Servidor retornou HTTP " + httpCode);
                        }

                        in = new BufferedInputStream(conn.getInputStream());
                        ByteArrayOutputStream baos = new ByteArrayOutputStream();
                        byte[] buf = new byte[4096];
                        int total = 0;
                        int read;
                        while ((read = in.read(buf)) != -1) {
                            total += read;
                            if (total > UPDATE_JSON_MAX_BYTES) {
                                throw new IOException("Arquivo version.json excede o tamanho máximo permitido.");
                            }
                            baos.write(buf, 0, read);
                        }

                        String jsonText = new String(baos.toByteArray(), StandardCharsets.UTF_8);
                        JSONObject remote = new JSONObject(jsonText);
                        long remoteVersionCode = remote.optLong("versionCode", 0L);
                        String latestVersion = remote.optString("versionName", "").trim();
                        String apkUrl = remote.optString("apkUrl", "").trim();
                        String notes = remote.optString("notes", "").trim();
                        boolean hasUpdate = remoteVersionCode > currentCode;

                        result.put("ok", true);
                        result.put("hasUpdate", hasUpdate);
                        result.put("currentVersion", currentVersion);
                        result.put("latestVersion", latestVersion);
                        result.put("latestCode", remoteVersionCode);
                        result.put("apkUrl", apkUrl);
                        result.put("notes", notes);
                        result.put("error", "");
                    } catch (Exception e) {
                        try {
                            result.put("ok", false);
                            result.put("hasUpdate", false);
                            result.put("currentVersion", currentVersion);
                            result.put("latestVersion", "");
                            result.put("latestCode", 0);
                            result.put("apkUrl", "");
                            result.put("notes", "");
                            result.put("error", e.getMessage() != null ? e.getMessage() : "Falha ao verificar atualizações.");
                        } catch (Exception ignored) {
                        }
                    } finally {
                        if (in != null) {
                            try {
                                in.close();
                            } catch (IOException ignored) {
                            }
                        }
                        if (conn != null) {
                            conn.disconnect();
                        }
                    }
                    sendUpdateCheckResult(result);
                }
            }).start();
        }

        @JavascriptInterface
        public void downloadAndInstallUpdate(final String apkUrl, final String versionName) {
            final String trimmedUrl = apkUrl != null ? apkUrl.trim() : "";
            final String safeVersion = (versionName != null && !versionName.trim().isEmpty())
                    ? versionName.trim() : "";

            if (!isAllowedUpdateUrl(trimmedUrl)) {
                sendUpdateProgress(-1, "URL de atualização não autorizada.");
                return;
            }
            if (updateDownloadInProgress) {
                sendUpdateProgress(0, "Download de atualização já está em andamento...");
                return;
            }

            updateDownloadInProgress = true;
            new Thread(new Runnable() {
                @Override
                public void run() {
                    HttpURLConnection conn = null;
                    InputStream in = null;
                    FileOutputStream out = null;
                    File tempFile = null;
                    try {
                        String versionLabel = safeVersion.isEmpty() ? "" : (" v" + safeVersion);
                        sendUpdateProgress(0, "Conectando para baixar atualização" + versionLabel + "...");

                        File updatesDir = new File(getCacheDir(), "updates");
                        if (!updatesDir.exists() && !updatesDir.mkdirs()) {
                            throw new IOException("Não foi possível criar diretório de atualizações.");
                        }

                        File finalFile = new File(updatesDir, UPDATE_APK_FILENAME);
                        tempFile = new File(updatesDir, UPDATE_APK_FILENAME + ".tmp");
                        if (tempFile.exists()) {
                            //noinspection ResultOfMethodCallIgnored
                            tempFile.delete();
                        }

                        conn = openUpdateConnection(trimmedUrl, "PraiaPedidos/" + APP_VERSION_NAME);
                        int httpCode = conn.getResponseCode();
                        if (httpCode != HttpURLConnection.HTTP_OK) {
                            throw new IOException("Falha ao baixar APK (HTTP " + httpCode + ").");
                        }

                        long totalBytes = conn.getContentLengthLong();
                        in = new BufferedInputStream(conn.getInputStream());
                        out = new FileOutputStream(tempFile);

                        byte[] buffer = new byte[8192];
                        long downloaded = 0L;
                        int lastPct = 0;
                        int read;
                        while ((read = in.read(buffer)) != -1) {
                            out.write(buffer, 0, read);
                            downloaded += read;

                            if (totalBytes > 0L) {
                                int pct = (int) ((downloaded * 100L) / totalBytes);
                                if (pct > 99) {
                                    pct = 99;
                                }
                                if (pct > lastPct) {
                                    lastPct = pct;
                                    sendUpdateProgress(pct, "Baixando atualização" + versionLabel + "... " + pct + "%");
                                }
                            } else {
                                int estPct = (int) Math.min(95L, downloaded / 32768L);
                                if (estPct > lastPct) {
                                    lastPct = estPct;
                                    sendUpdateProgress(estPct, "Baixando atualização" + versionLabel + "... " + estPct + "%");
                                }
                            }
                        }
                        out.flush();
                        out.close();
                        out = null;

                        if (!isValidApkZipHeader(tempFile)) {
                            throw new IOException("Arquivo baixado não é um APK válido.");
                        }

                        if (finalFile.exists() && !finalFile.delete()) {
                            throw new IOException("Não foi possível substituir APK anterior em cache.");
                        }
                        if (!tempFile.renameTo(finalFile)) {
                            throw new IOException("Não foi possível finalizar arquivo de atualização.");
                        }
                        tempFile = null;

                        sendUpdateProgress(100, "Download concluído! Abrindo instalador...");
                        launchApkInstaller(finalFile);
                    } catch (Exception e) {
                        if (tempFile != null && tempFile.exists()) {
                            //noinspection ResultOfMethodCallIgnored
                            tempFile.delete();
                        }
                        String msg = e.getMessage() != null ? e.getMessage() : "Erro ao baixar atualização.";
                        sendUpdateProgress(-1, "Erro na atualização: " + msg);
                        showToastOnUi("Falha ao baixar atualização: " + msg);
                    } finally {
                        if (out != null) {
                            try {
                                out.close();
                            } catch (IOException ignored) {
                            }
                        }
                        if (in != null) {
                            try {
                                in.close();
                            } catch (IOException ignored) {
                            }
                        }
                        if (conn != null) {
                            conn.disconnect();
                        }
                        updateDownloadInProgress = false;
                    }
                }
            }).start();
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

        @JavascriptInterface
        public void startVoiceListening() {
            mainHandler.post(new Runnable() {
                @Override
                public void run() {
                    startNativeVoiceRecognition();
                }
            });
        }

        @JavascriptInterface
        public void stopVoiceListening() {
            mainHandler.post(new Runnable() {
                @Override
                public void run() {
                    stopNativeVoiceRecognition();
                }
            });
        }

        @JavascriptInterface
        public void speakText(final String text) {
            final String cleanText = cleanTextForSpeech(text);
            if (cleanText.isEmpty()) {
                return;
            }
            mainHandler.post(new Runnable() {
                @Override
                public void run() {
                    speakCleanText(cleanText);
                }
            });
        }

        @JavascriptInterface
        public void stopSpeaking() {
            mainHandler.post(new Runnable() {
                @Override
                public void run() {
                    stopTtsSpeaking();
                }
            });
        }

        @JavascriptInterface
        public String getAiApiKey() {
            SharedPreferences prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE);
            return prefs.getString(PREFS_KEY_AI_API_KEY, "");
        }

        @JavascriptInterface
        public void saveAiApiKey(String key) {
            SharedPreferences prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE);
            String cleanKey = key != null ? key.trim() : "";
            prefs.edit().putString(PREFS_KEY_AI_API_KEY, cleanKey).apply();
        }

        @JavascriptInterface
        public void callGeminiAssistant(final String systemPrompt, final String historyJson, final String userMessage) {
            SharedPreferences prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE);
            final String apiKey = prefs.getString(PREFS_KEY_AI_API_KEY, "").trim();
            if (apiKey.isEmpty()) {
                sendAiResponse(false, "NO_API_KEY");
                return;
            }

            new Thread(new Runnable() {
                @Override
                public void run() {
                    try {
                        JSONObject requestBody = buildGeminiRequestBody(systemPrompt, historyJson, userMessage);
                        JSONArray contents = requestBody.optJSONArray("contents");
                        if (contents == null || contents.length() == 0) {
                            sendAiResponse(false, "Nenhuma mensagem enviada para a IA.");
                            return;
                        }
                        byte[] payloadBytes = requestBody.toString().getBytes(StandardCharsets.UTF_8);

                        SimpleHttpResponse resp = postGeminiToModel(GEMINI_MODEL_PRIMARY, apiKey, payloadBytes);
                        if (resp.statusCode == HttpURLConnection.HTTP_NOT_FOUND) {
                            resp = postGeminiToModel(GEMINI_MODEL_FALLBACK, apiKey, payloadBytes);
                        }

                        if (resp.statusCode >= 200 && resp.statusCode < 300) {
                            String replyText = extractGeminiReplyText(resp.body);
                            sendAiResponse(true, replyText);
                        } else {
                            sendAiResponse(false, mapGeminiHttpError(resp.statusCode, resp.body, apiKey));
                        }
                    } catch (UnknownHostException e) {
                        sendAiResponse(false, "Sem conexão com a internet para consultar a IA Gemini.");
                    } catch (SocketTimeoutException e) {
                        sendAiResponse(false, "Tempo esgotado ao aguardar resposta da IA Gemini.");
                    } catch (Exception e) {
                        String msg = e.getMessage() != null ? sanitizeSecret(e.getMessage(), apiKey) : "Erro ao consultar a IA Gemini.";
                        sendAiResponse(false, msg);
                    }
                }
            }).start();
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
