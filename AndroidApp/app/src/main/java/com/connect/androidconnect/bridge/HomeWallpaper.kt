package com.connect.androidconnect.bridge

import android.annotation.SuppressLint
import android.app.WallpaperManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.util.Log
import com.connect.androidconnect.core.Wallpaper
import java.io.ByteArrayOutputStream

/** A small copy of the home screen picture, for the phone drawn in the Mac app. */
object HomeWallpaper {
    private const val WIDTH = 240
    private const val HEIGHT = 480

    // Android allows this to apps with all-files access, which the bridge can't run without.
    @SuppressLint("MissingPermission")
    @Synchronized fun read(context: Context, have: Int): Wallpaper? = try {
        val manager = WallpaperManager.getInstance(context)
        val id = manager.getWallpaperId(WallpaperManager.FLAG_SYSTEM)
        when {
            manager.wallpaperInfo != null -> null // A live wallpaper is a running app, not a picture.
            id > 0 && id == have -> Wallpaper(id, ByteArray(0))
            else -> manager.drawable?.let { picture ->
                val w = picture.intrinsicWidth; val h = picture.intrinsicHeight
                if (w <= 0 || h <= 0) null else {
                    // Fill the little screen and trim what sticks out, the way a phone does.
                    val scale = maxOf(WIDTH / w.toFloat(), HEIGHT / h.toFloat())
                    val small = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
                    Canvas(small).apply { translate((WIDTH - w * scale) / 2, (HEIGHT - h * scale) / 2); scale(scale, scale) }.let { picture.setBounds(0, 0, w, h); picture.draw(it) }
                    val out = ByteArrayOutputStream()
                    small.compress(Bitmap.CompressFormat.JPEG, 85, out); small.recycle()
                    Wallpaper(id, out.toByteArray())
                }
            }.also { manager.forgetLoadedWallpaper() }
        }
    } catch (e: Exception) {
        Log.w("HomeWallpaper", "Couldn't read it: ${e.message}"); null
    }
}
