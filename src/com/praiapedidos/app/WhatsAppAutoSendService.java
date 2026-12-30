package com.praiapedidos.app;

import android.accessibilityservice.AccessibilityService;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.text.TextUtils;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import android.widget.Toast;

import java.io.File;
import java.net.URLEncoder;
import java.util.ArrayList;
import java.util.List;

/**
 * Serviço opcional de Acessibilidade do Praia Pedidos para envio automático em fila
 * pelo WhatsApp Business (com.whatsapp.w4b) ou WhatsApp (com.whatsapp).
 *
 * Só atua quando armado explicitamente pelo usuário ao clicar em "Enviar Pedido",
 * com tempo limite de segurança (TTL) e desarme imediato ao finalizar a fila.
 */
public class WhatsAppAutoSendService extends AccessibilityService {

    public static final class PendingTarget {
        public final String phone;
        public final String message;
        public final String photoFilename;
        public final String name;

        public PendingTarget(String phone, String message, String photoFilename, String name) {
            this.phone = phone != null ? phone : "";
            this.message = message != null ? message : "";
            this.photoFilename = photoFilename != null ? photoFilename : "";
            this.name = name != null ? name : "";
        }
    }

    private static final long QUEUE_TTL_MS = 60000L;
    private static final long CLICK_COOLDOWN_MS = 1600L;
    private static final long NEXT_TARGET_DELAY_MS = 1300L;

    private static final Object LOCK = new Object();
    private static final List<PendingTarget> QUEUE = new ArrayList<PendingTarget>();
    private static int currentIndex = -1;
    private static long armedUntilMs = 0L;
    private static long lastClickAtMs = 0L;
    private static boolean awaitingSendClick = false;
    private static volatile WhatsAppAutoSendService activeInstance = null;

    private final Handler handler = new Handler(Looper.getMainLooper());

    public static boolean isServiceEnabled(Context context) {
        if (context == null) {
            return false;
        }
        try {
            int enabled = Settings.Secure.getInt(
                    context.getContentResolver(),
                    Settings.Secure.ACCESSIBILITY_ENABLED,
                    0
            );
            if (enabled != 1) {
                return false;
            }
            String settingValue = Settings.Secure.getString(
                    context.getContentResolver(),
                    Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            );
            if (TextUtils.isEmpty(settingValue)) {
                return false;
            }
            String expectedFull = context.getPackageName() + "/" + WhatsAppAutoSendService.class.getName();
            String expectedShort = context.getPackageName() + "/." + WhatsAppAutoSendService.class.getSimpleName();
            TextUtils.SimpleStringSplitter splitter = new TextUtils.SimpleStringSplitter(':');
            splitter.setString(settingValue);
            while (splitter.hasNext()) {
                String comp = splitter.next();
                if (expectedFull.equalsIgnoreCase(comp) || expectedShort.equalsIgnoreCase(comp)) {
                    return true;
                }
            }
        } catch (Exception ignored) {
        }
        return false;
    }

    public static boolean startQueue(Context context, List<PendingTarget> targets) {
        if (context == null || targets == null || targets.isEmpty()) {
            return false;
        }
        if (!isServiceEnabled(context)) {
            return false;
        }
        synchronized (LOCK) {
            QUEUE.clear();
            for (PendingTarget t : targets) {
                if (t != null && !TextUtils.isEmpty(t.phone)) {
                    QUEUE.add(t);
                }
            }
            if (QUEUE.isEmpty()) {
                disarmLocked();
                return false;
            }
            currentIndex = 0;
            armedUntilMs = System.currentTimeMillis() + QUEUE_TTL_MS;
            lastClickAtMs = 0L;
            awaitingSendClick = true;
        }
        return launchTargetByIndex(context.getApplicationContext(), 0);
    }

    public static void disarm() {
        synchronized (LOCK) {
            disarmLocked();
        }
    }

    private static void disarmLocked() {
        QUEUE.clear();
        currentIndex = -1;
        armedUntilMs = 0L;
        awaitingSendClick = false;
    }

    @Override
    protected void onServiceConnected() {
        super.onServiceConnected();
        activeInstance = this;
    }

    @Override
    public void onDestroy() {
        if (activeInstance == this) {
            activeInstance = null;
        }
        disarm();
        super.onDestroy();
    }

    @Override
    public void onInterrupt() {
        disarm();
    }

    @Override
    public void onAccessibilityEvent(AccessibilityEvent event) {
        if (event == null) {
            return;
        }
        long now = System.currentTimeMillis();
        synchronized (LOCK) {
            if (!awaitingSendClick || currentIndex < 0 || currentIndex >= QUEUE.size()) {
                return;
            }
            if (now > armedUntilMs) {
                disarmLocked();
                return;
            }
            if (now - lastClickAtMs < CLICK_COOLDOWN_MS) {
                return;
            }
        }

        CharSequence pkgCs = event.getPackageName();
        String pkg = pkgCs != null ? pkgCs.toString() : "";
        if (!"com.whatsapp.w4b".equals(pkg) && !"com.whatsapp".equals(pkg)) {
            return;
        }

        AccessibilityNodeInfo root = getRootInActiveWindow();
        if (root == null) {
            return;
        }

        try {
            AccessibilityNodeInfo sendBtn = findSendButton(root, pkg);
            if (sendBtn != null) {
                boolean clicked = clickNodeOrParent(sendBtn);
                sendBtn.recycle();
                if (clicked) {
                    final int nextIdx;
                    final int total;
                    synchronized (LOCK) {
                        lastClickAtMs = System.currentTimeMillis();
                        awaitingSendClick = false;
                        armedUntilMs = lastClickAtMs + QUEUE_TTL_MS;
                        nextIdx = currentIndex + 1;
                        total = QUEUE.size();
                    }

                    handler.postDelayed(new Runnable() {
                        @Override
                        public void run() {
                            if (nextIdx < total) {
                                synchronized (LOCK) {
                                    currentIndex = nextIdx;
                                    awaitingSendClick = true;
                                }
                                launchTargetByIndex(getApplicationContext(), nextIdx);
                            } else {
                                disarm();
                                bringAppToFront(getApplicationContext(), total);
                            }
                        }
                    }, NEXT_TARGET_DELAY_MS);
                }
            }
        } finally {
            try {
                root.recycle();
            } catch (Exception ignored) {
            }
        }
    }

    private static AccessibilityNodeInfo findSendButton(AccessibilityNodeInfo root, String pkg) {
        String[] viewIds = new String[]{
                pkg + ":id/send",
                "com.whatsapp.w4b:id/send",
                "com.whatsapp:id/send"
        };
        for (String id : viewIds) {
            try {
                List<AccessibilityNodeInfo> nodes = root.findAccessibilityNodeInfosByViewId(id);
                if (nodes != null) {
                    for (AccessibilityNodeInfo n : nodes) {
                        if (n != null && n.isVisibleToUser() && n.isEnabled()) {
                            return n;
                        }
                        if (n != null) {
                            n.recycle();
                        }
                    }
                }
            } catch (Exception ignored) {
            }
        }
        return findNodeBySendDescription(root);
    }

    private static AccessibilityNodeInfo findNodeBySendDescription(AccessibilityNodeInfo node) {
        if (node == null) {
            return null;
        }
        CharSequence desc = node.getContentDescription();
        if (desc != null) {
            String lower = desc.toString().trim().toLowerCase();
            if (("enviar".equals(lower) || "send".equals(lower)) && node.isVisibleToUser() && node.isEnabled()) {
                return AccessibilityNodeInfo.obtain(node);
            }
        }
        int count = node.getChildCount();
        for (int i = 0; i < count; i++) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child != null) {
                AccessibilityNodeInfo found = findNodeBySendDescription(child);
                child.recycle();
                if (found != null) {
                    return found;
                }
            }
        }
        return null;
    }

    private static boolean clickNodeOrParent(AccessibilityNodeInfo node) {
        AccessibilityNodeInfo current = AccessibilityNodeInfo.obtain(node);
        int depth = 0;
        while (current != null && depth < 4) {
            if (current.isClickable() && current.isEnabled()) {
                boolean ok = current.performAction(AccessibilityNodeInfo.ACTION_CLICK);
                current.recycle();
                return ok;
            }
            AccessibilityNodeInfo parent = current.getParent();
            current.recycle();
            current = parent;
            depth++;
        }
        if (current != null) {
            current.recycle();
        }
        return false;
    }

    private static boolean launchTargetByIndex(Context ctx, int idx) {
        PendingTarget target;
        synchronized (LOCK) {
            if (idx < 0 || idx >= QUEUE.size()) {
                disarmLocked();
                return false;
            }
            target = QUEUE.get(idx);
        }
        return openWhatsAppBusinessTarget(ctx, target);
    }

    private static boolean openWhatsAppBusinessTarget(Context ctx, PendingTarget target) {
        try {
            String digits = target.phone != null ? target.phone.replaceAll("\\D+", "") : "";
            String safeMessage = target.message != null ? target.message : "";
            String photoName = target.photoFilename != null ? target.photoFilename.trim() : "";

            if (!TextUtils.isEmpty(photoName)) {
                File photoFile = new File(new File(ctx.getCacheDir(), "photos"), photoName);
                if (photoFile.exists() && photoFile.isFile() && photoFile.length() > 0L) {
                    Uri photoUri = PdfShareProvider.getUriForPhoto(photoFile.getName());
                    if (tryStartPhotoIntent(ctx, photoUri, safeMessage, digits, "com.whatsapp.w4b")) {
                        return true;
                    }
                    if (tryStartPhotoIntent(ctx, photoUri, safeMessage, digits, "com.whatsapp")) {
                        return true;
                    }
                }
            }

            if (!TextUtils.isEmpty(digits)) {
                String encodedText = URLEncoder.encode(safeMessage, "UTF-8").replace("+", "%20");
                Uri waUri = Uri.parse("whatsapp://send?phone=" + digits + "&text=" + encodedText);

                if (tryStartViewIntent(ctx, waUri, "com.whatsapp.w4b")) {
                    return true;
                }
                if (tryStartViewIntent(ctx, waUri, "com.whatsapp")) {
                    return true;
                }
            }
        } catch (Exception ignored) {
        }
        disarm();
        return false;
    }

    private static boolean tryStartViewIntent(Context ctx, Uri uri, String pkg) {
        try {
            Intent intent = new Intent(Intent.ACTION_VIEW, uri);
            intent.setPackage(pkg);
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
            ctx.startActivity(intent);
            return true;
        } catch (ActivityNotFoundException | SecurityException ignored) {
            return false;
        }
    }

    private static boolean tryStartPhotoIntent(Context ctx, Uri photoUri, String caption, String digits, String pkg) {
        try {
            Intent intent = new Intent(Intent.ACTION_SEND);
            intent.setType("image/jpeg");
            intent.putExtra(Intent.EXTRA_STREAM, photoUri);
            intent.putExtra(Intent.EXTRA_TEXT, caption);
            if (!TextUtils.isEmpty(digits)) {
                intent.putExtra("jid", digits + "@s.whatsapp.net");
            }
            intent.setPackage(pkg);
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
            intent.setClipData(ClipData.newRawUri("foto", photoUri));
            try {
                ctx.grantUriPermission(pkg, photoUri, Intent.FLAG_GRANT_READ_URI_PERMISSION);
            } catch (Exception ignored) {
            }
            ctx.startActivity(intent);
            return true;
        } catch (ActivityNotFoundException | SecurityException ignored) {
            return false;
        }
    }

    private static void bringAppToFront(final Context ctx, final int totalSent) {
        try {
            Intent back = new Intent(ctx, MainActivity.class);
            back.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT);
            ctx.startActivity(back);
            new Handler(Looper.getMainLooper()).post(new Runnable() {
                @Override
                public void run() {
                    Toast.makeText(
                            ctx,
                            "Envio automático concluído (" + totalSent + " destinatário(s))!",
                            Toast.LENGTH_LONG
                    ).show();
                }
            });
        } catch (Exception ignored) {
        }
    }
}
