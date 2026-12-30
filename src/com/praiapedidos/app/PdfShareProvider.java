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

/**
 * ContentProvider puro (sem AndroidX FileProvider) para compartilhar PDFs
 * gerados em &lt;cacheDir&gt;/pdfs/&lt;filename&gt; com segurança.
 */
public class PdfShareProvider extends ContentProvider {

    public static final String AUTHORITY = "com.praiapedidos.app.pdfprovider";
    private static final String PDF_PATH_SEGMENT = "pdfs";
    private static final String MIME_PDF = "application/pdf";

    public static Uri getUriForFile(String filename) {
        return new Uri.Builder()
                .scheme("content")
                .authority(AUTHORITY)
                .appendPath(PDF_PATH_SEGMENT)
                .appendPath(filename)
                .build();
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public String getType(Uri uri) {
        return MIME_PDF;
    }

    @Override
    public String[] getStreamTypes(Uri uri, String mimeTypeFilter) {
        if (mimeTypeFilter == null
                || "*/*".equals(mimeTypeFilter)
                || "application/*".equals(mimeTypeFilter)
                || MIME_PDF.equals(mimeTypeFilter)) {
            return new String[]{MIME_PDF};
        }
        return null;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (mode == null || mode.contains("w") || mode.contains("t")) {
            throw new SecurityException("Acesso somente leitura permitido para PDFs.");
        }
        File file = resolveSafeFile(uri);
        if (file == null || !file.exists() || !file.isFile()) {
            throw new FileNotFoundException("Arquivo PDF não encontrado: " + uri);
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
        if (!PDF_PATH_SEGMENT.equals(segments.get(0))) {
            return null;
        }

        String filename = segments.get(1);
        if (!isSafeFilename(filename)) {
            return null;
        }

        File pdfsDir = new File(context.getCacheDir(), PDF_PATH_SEGMENT);
        File target = new File(pdfsDir, filename);

        try {
            String baseCanonical = pdfsDir.getCanonicalPath();
            String targetCanonical = target.getCanonicalPath();
            if (!targetCanonical.startsWith(baseCanonical + File.separator)) {
                return null;
            }
        } catch (IOException e) {
            return null;
        }

        return target;
    }

    private static boolean isSafeFilename(String filename) {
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
        return filename.toLowerCase(java.util.Locale.US).endsWith(".pdf");
    }
}
