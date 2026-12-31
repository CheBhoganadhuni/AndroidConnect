package com.connect.androidconnect.bridge

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaScannerConnection
import android.media.ThumbnailUtils
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.MediaStore
import android.util.Size
import com.connect.androidconnect.core.Entry
import com.connect.androidconnect.core.MediaIndex
import com.connect.androidconnect.core.Volume
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Semaphore

fun storageVolumes(context: Context): List<Volume> {
    val primary = Volume("Phone storage", Environment.getExternalStorageDirectory())
    if (Build.VERSION.SDK_INT < 30) return listOf(primary)
    val cards = context.getSystemService(StorageManager::class.java).storageVolumes
        .filter { !it.isPrimary && it.state == Environment.MEDIA_MOUNTED }
        .mapNotNull { v -> v.directory?.let { Volume(v.getDescription(context) ?: "SD card", it) } }
    return listOf(primary) + cards
}

/**
 * Asks Android's own media database for recents, categories and search. It is already sorted and
 * indexed, so this takes milliseconds where walking the whole storage took seconds.
 */
class AndroidMediaIndex(private val context: Context, private val onSaved: (File) -> Unit) : MediaIndex {

    private val uri = MediaStore.Files.getContentUri("external")
    private val decoding = Semaphore(3)

    override fun recent(limit: Int) = query(null, emptyList(), limit)

    override fun byType(type: String, limit: Int): List<Entry> {
        val ext = TYPES[type] ?: return emptyList()
        return query(ext.joinToString(" OR ", "(", ")") { "$DATA LIKE ?" }, ext.map { "%.$it" }, limit)
    }

    override fun search(query: String, limit: Int): List<Entry> {
        val words = query.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }.take(6)
        if (words.isEmpty()) return emptyList()
        val args = words.map { "%" + it.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%" }
        return query(words.joinToString(" AND ") { "${MediaStore.Files.FileColumns.DISPLAY_NAME} LIKE ? ESCAPE '\\'" }, args, limit)
    }

    fun changedSince(epochSeconds: Long): List<Entry> = query(
        "(${MediaStore.Files.FileColumns.DATE_ADDED} >= ? OR ${MediaStore.Files.FileColumns.DATE_MODIFIED} >= ?)",
        listOf("$epochSeconds", "$epochSeconds"), 50)

    private fun query(where: String?, args: List<String>, limit: Int): List<Entry> {
        val selection = listOfNotNull(where, "$DATA NOT LIKE '%/Android/data/%'", "$DATA NOT LIKE '%/Android/obb/%'", "$DATA NOT LIKE '%/.%'").joinToString(" AND ")
        val order = MediaStore.Files.FileColumns.DATE_MODIFIED
        val out = ArrayList<Entry>()
        val columns = arrayOf(DATA, MediaStore.Files.FileColumns.SIZE, order, MediaStore.Files.FileColumns.MIME_TYPE)
        context.contentResolver.query(uri, columns, Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
            putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, args.toTypedArray())
            putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "$order DESC")
        }, null)?.use { c ->
            while (c.moveToNext() && out.size < limit) {
                val f = File(c.getString(0) ?: continue)
                // Asking the disk about each file is slow, so only do it for rows that might be a folder.
                if (c.isNull(1) || c.isNull(3)) { if (f.isFile) out.add(Entry(f)) }
                else out.add(Entry(f, false, c.getLong(1), c.getLong(2) * 1000))
            }
        }
        return out
    }

    override fun thumbnail(file: File, size: Int): ByteArray? {
        val kind = TYPES.entries.firstOrNull { file.extension.lowercase() in it.value }?.key ?: return null
        decoding.acquire()
        try {
            val bmp = runCatching {
                if (Build.VERSION.SDK_INT >= 29) when (kind) {
                    "images" -> ThumbnailUtils.createImageThumbnail(file, Size(size, size), null)
                    "videos" -> ThumbnailUtils.createVideoThumbnail(file, Size(size, size), null)
                    "audio" -> ThumbnailUtils.createAudioThumbnail(file, Size(size, size), null)
                    else -> null
                } else legacy(file, kind, size)
            }.getOrNull() ?: return null
            return ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.JPEG, 82, it); bmp.recycle() }.toByteArray()
        } finally { decoding.release() }
    }

    @Suppress("DEPRECATION")
    private fun legacy(file: File, kind: String, size: Int): Bitmap? = when (kind) {
        "images" -> {
            val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.path, o)
            var sample = 1
            while (maxOf(o.outWidth, o.outHeight) / (sample * 2) >= size) sample *= 2
            BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })
        }
        "videos" -> ThumbnailUtils.createVideoThumbnail(file.path, MediaStore.Images.Thumbnails.MINI_KIND)
        else -> null
    }

    override fun onReceived(file: File) {
        onSaved(file)
        MediaScannerConnection.scanFile(context, arrayOf(file.absolutePath), null, null)
    }

    companion object {
        @Suppress("DEPRECATION") private const val DATA = MediaStore.Files.FileColumns.DATA
        val TYPES = mapOf(
            "images" to listOf("jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "bmp", "dng"),
            "videos" to listOf("mp4", "mov", "mkv", "avi", "wmv", "3gp", "webm", "m4v"),
            "audio" to listOf("mp3", "m4a", "flac", "wav", "ogg", "aac", "opus", "amr"),
            "documents" to listOf("pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv", "rtf", "epub", "md"),
            "archives" to listOf("zip", "rar", "7z", "tar", "gz"),
            "apks" to listOf("apk"),
        )
    }
}
