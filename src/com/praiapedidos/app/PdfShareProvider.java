package com.praiapedidos.app;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.util.List;
import java.util.Locale;

/**
 * ContentProvider puro (sem AndroidX FileProvider) para servir arquivos com segurança:
 * - /pdfs/&lt;filename&gt;.pdf    -> &lt;cacheDir&gt;/pdfs/&lt;filename&gt;.pdf    (application/pdf, somente leitura)
 * - /updates/&lt;filename&gt;.apk -> &lt;cacheDir&gt;/updates/&lt;filename&gt;.apk (application/vnd.android.package-archive, somente leitura)
 * - /photos/&lt;filename&gt;.jpg  -> &lt;cacheDir&gt;/photos/&lt;filename&gt;.jpg  (image/jpeg, leitura e escrita para câmera)
 */
public class PdfShareProvider extends ContentProvider {

    public static final String AUTHORITY = "com.praiapedidos.app.pdfprovider";
    private static final String PDF_PATH_SEGMENT = "pdfs";
    private static final String UPDATE_PATH_SEGMENT = "updates";
    private static final String PHOTO_PATH_SEGMENT = "photos";
    private static final String MIME_PDF = "application/pdf";
    private static final String MIME_APK = "application/vnd.android.package-archive";
    private static final String MIME_JPEG = "image/jpeg";

    public static Uri getUriForFile(String filename) {
        return new Uri.Builder()
                .scheme("content")
                .authority(AUTHORITY)
                .appendPath(PDF_PATH_SEGMENT)
                .appendPath(filename)
                .build();
    }

    public static Uri getUriForUpdate(String filename) {
        return new Uri.Builder()
                .scheme("content")
                .authority(AUTHORITY)
                .appendPath(UPDATE_PATH_SEGMENT)
                .appendPath(filename)
                .build();
    }

    public static Uri getUriForPhoto(String filename) {
        return new Uri.Builder()
                .scheme("content")
                .authority(AUTHORITY)
                .appendPath(PHOTO_PATH_SEGMENT)
                .appendPath(filename)
                .build();
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public String getType(Uri uri) {
        String category = getCategorySegment(uri);
        if (UPDATE_PATH_SEGMENT.equals(category)) {
            return MIME_APK;
        }
        if (PDF_PATH_SEGMENT.equals(category)) {
            return MIME_PDF;
        }
        if (PHOTO_PATH_SEGMENT.equals(category)) {
            return MIME_JPEG;
        }
        return null;
    }

    @Override
    public String[] getStreamTypes(Uri uri, String mimeTypeFilter) {
        String mime = getType(uri);
        if (mime == null) {
            return null;
        }
        if (mimeTypeFilter == null
                || "*/*".equals(mimeTypeFilter)
                || mime.equals(mimeTypeFilter)
                || ("application/*".equals(mimeTypeFilter) && mime.startsWith("application/"))
                || ("image/*".equals(mimeTypeFilter) && mime.startsWith("image/"))) {
            return new String[]{mime};
        }
        return null;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        String category = getCategorySegment(uri);
        if (PHOTO_PATH_SEGMENT.equals(category)) {
            File file = resolveSafeFile(uri);
            if (file == null) {
                throw new FileNotFoundException("Caminho de foto inválido: " + uri);
            }
            if (mode == null || mode.trim().isEmpty()) {
                throw new SecurityException("Modo de acesso inválido.");
            }
            final int pfdMode;
            try {
                pfdMode = ParcelFileDescriptor.parseMode(mode);
            } catch (IllegalArgumentException e) {
                throw new FileNotFoundException("Modo inválido para foto: " + mode);
            }

            boolean wantsWrite = (pfdMode & (ParcelFileDescriptor.MODE_WRITE_ONLY
                    | ParcelFileDescriptor.MODE_READ_WRITE
                    | ParcelFileDescriptor.MODE_CREATE
                    | ParcelFileDescriptor.MODE_TRUNCATE)) != 0;

            if (wantsWrite) {
                File photosDir = file.getParentFile();
                if (photosDir == null || (!photosDir.exists() && !photosDir.mkdirs())) {
                    throw new FileNotFoundException("Não foi possível preparar pasta de fotos.");
                }
                try {
                    String dirCanonical = photosDir.getCanonicalPath();
                    String fileCanonical = file.getCanonicalPath();
                    if (!fileCanonical.startsWith(dirCanonical + File.separator)) {
                        throw new SecurityException("Acesso fora do diretório de fotos bloqueado.");
                    }
                } catch (IOException e) {
                    throw new FileNotFoundException("Falha ao validar caminho canônico da foto.");
                }
                int effectiveMode = file.exists() ? pfdMode : (pfdMode | ParcelFileDescriptor.MODE_CREATE);
                return ParcelFileDescriptor.open(file, effectiveMode);
            }

            if (!file.exists() || !file.isFile()) {
                throw new FileNotFoundException("Foto não encontrada: " + uri);
            }
            return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY);
        }

        // Para /pdfs/*.pdf e /updates/*.apk: estritamente somente leitura (MODE_READ_ONLY)
        if (mode == null || mode.trim().isEmpty()) {
            throw new SecurityException("Acesso somente leitura permitido.");
        }
        final int readOnlyMode;
        try {
            readOnlyMode = ParcelFileDescriptor.parseMode(mode);
        } catch (IllegalArgumentException e) {
            throw new SecurityException("Modo de acesso inválido para arquivo somente leitura.");
        }
        if (readOnlyMode != ParcelFileDescriptor.MODE_READ_ONLY) {
            throw new SecurityException("Acesso somente leitura permitido.");
        }
        File file = resolveSafeFile(uri);
        if (file == null || !file.exists() || !file.isFile()) {
            throw new FileNotFoundException("Arquivo não encontrado: " + uri);
        }
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        File file = resolveSafeFile(uri);
        String[] cols = (projection != null && projection.length > 0)
                ? projection
                : new String[]{OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE};

        MatrixCursor cursor = new MatrixCursor(cols, 1);
        if (file == null || !file.exists() || !file.isFile()) {
            return cursor;
        }

        Object[] row = new Object[cols.length];
        for (int i = 0; i < cols.length; i++) {
            String col = cols[i];
            if (OpenableColumns.DISPLAY_NAME.equals(col)) {
                row[i] = file.getName();
            } else if (OpenableColumns.SIZE.equals(col)) {
                row[i] = file.length();
            } else {
                row[i] = null;
            }
        }
        cursor.addRow(row);
        return cursor;
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        throw new UnsupportedOperationException("Operação insert não suportada.");
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException("Operação delete não suportada.");
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException("Operação update não suportada.");
    }

    private String getCategorySegment(Uri uri) {
        if (uri == null || !AUTHORITY.equals(uri.getAuthority())) {
            return null;
        }
        List<String> segments = uri.getPathSegments();
        if (segments == null || segments.size() != 2) {
            return null;
        }
        return segments.get(0);
    }

    private File resolveSafeFile(Uri uri) {
        Context context = getContext();
        if (context == null || uri == null) {
            return null;
        }
        if (!AUTHORITY.equals(uri.getAuthority())) {
            return null;
        }

        List<String> segments = uri.getPathSegments();
        if (segments == null || segments.size() != 2) {
            return null;
        }

        String category = segments.get(0);
        String filename = segments.get(1);

        if (PDF_PATH_SEGMENT.equals(category)) {
            if (!isSafeFilename(filename, ".pdf")) {
                return null;
            }
        } else if (UPDATE_PATH_SEGMENT.equals(category)) {
            if (!isSafeFilename(filename, ".apk")) {
                return null;
            }
        } else if (PHOTO_PATH_SEGMENT.equals(category)) {
            if (!isSafeFilename(filename, ".jpg")) {
                return null;
            }
        } else {
            return null;
        }

        File baseDir = new File(context.getCacheDir(), category);
        File target = new File(baseDir, filename);

        try {
            String baseCanonical = baseDir.getCanonicalPath();
            String targetCanonical = target.getCanonicalPath();
            if (!targetCanonical.startsWith(baseCanonical + File.separator)) {
                return null;
            }
        } catch (IOException e) {
            return null;
        }

        return target;
    }

    private static boolean isSafeFilename(String filename, String requiredExtension) {
        if (filename == null || filename.isEmpty() || filename.length() > 160) {
            return false;
        }
        if (filename.contains("..") || filename.contains("/") || filename.contains("\\") || filename.indexOf('\0') >= 0) {
            return false;
        }
        for (int i = 0; i < filename.length(); i++) {
            char c = filename.charAt(i);
            boolean allowed = (c >= 'a' && c <= 'z')
                    || (c >= 'A' && c <= 'Z')
                    || (c >= '0' && c <= '9')
                    || c == '.' || c == '_' || c == '-';
            if (!allowed) {
                return false;
            }
        }
        String lower = filename.toLowerCase(Locale.US);
        return lower.length() > requiredExtension.length() && lower.endsWith(requiredExtension);
    }
}
