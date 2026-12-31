package com.connect.androidconnect.core

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.InputStream

class Entry(val file: File, val isFolder: Boolean, val size: Long, val modified: Long) {
    constructor(f: File) : this(f, f.isDirectory, if (f.isDirectory) 0L else f.length(), f.lastModified())
}

data class Volume(val name: String, val root: File)

/** Answers that need Android's media database. The rest of file handling is plain java.io. */
interface MediaIndex {
    fun recent(limit: Int): List<Entry>
    fun byType(type: String, limit: Int): List<Entry>
    fun search(query: String, limit: Int): List<Entry>
    fun thumbnail(file: File, size: Int): ByteArray?
    fun onReceived(file: File)
}

class PhoneFiles(private val volumes: () -> List<Volume>, val index: MediaIndex) {

    // MARK: Paths

    /** Resolves a path from the Mac, refusing anything that ends up outside shared storage. */
    fun resolve(path: String): File {
        val file = File(path).canonicalFile
        val inside = volumes().any {
            val root = it.root.canonicalPath
            file.path == root || file.path.startsWith("$root/")
        }
        if (!inside) throw BridgeException("forbidden", "That location isn't shared")
        return file
    }

    private fun volumeRoot(file: File): File = volumes().map { it.root.canonicalFile }
        .filter { file.path == it.path || file.path.startsWith(it.path + "/") }
        .maxByOrNull { it.path.length } ?: throw BridgeException("forbidden", "That location isn't shared")

    private fun visible(f: File) =
        !f.name.startsWith(".") && !(f.name == "Android" && volumes().any { it.root.canonicalPath == f.parentFile?.canonicalPath })

    fun array(entries: List<Entry>) = JSONArray().also { arr ->
        entries.forEach {
            arr.put(JSONObject().put("name", it.file.name).put("path", it.file.absolutePath).put("dir", it.isFolder)
                .put("size", it.size).put("modified", it.modified))
        }
    }

    // MARK: Browsing

    fun volumesJson() = JSONArray().also { arr ->
        volumes().forEach {
            arr.put(JSONObject().put("name", it.name).put("path", it.root.absolutePath)
                .put("total", it.root.totalSpace).put("free", it.root.usableSpace))
        }
    }

    fun list(path: String): JSONObject {
        val dir = resolve(path)
        if (!dir.isDirectory) throw BridgeException("not_found", "That folder no longer exists")
        val files = dir.listFiles() ?: throw BridgeException("denied", "The phone won't open this folder")
        return Wire.ok().put("path", dir.absolutePath).put("items", array(files.filter(::visible).map(::Entry)))
    }

    /** Every file below a folder, for downloading it whole. */
    fun tree(path: String): JSONObject {
        val root = resolve(path)
        if (!root.isDirectory) throw BridgeException("not_found", "That folder no longer exists")
        val arr = JSONArray()
        root.walkTopDown().onEnter { it == root || visible(it) }.filter { it.isFile && visible(it) }.forEach {
            if (arr.length() >= MAX_TREE) throw BridgeException("too_many", "That folder has more than $MAX_TREE files")
            arr.put(JSONObject().put("path", it.absolutePath).put("rel", it.relativeTo(root).path)
                .put("size", it.length()).put("modified", it.lastModified()))
        }
        return Wire.ok().put("name", root.name).put("files", arr)
    }

    /** Creates a new folder, adding a number if the name is taken, and returns its path. */
    fun createFolder(parent: String, name: String): File {
        val dir = resolve(parent)
        val target = unique(dir, cleanName(name))
        if (!target.mkdirs()) throw BridgeException("denied", "Couldn't create the folder")
        return target
    }

    // MARK: Receiving

    class Incoming internal constructor(val part: File, val target: File, val offset: Long, val size: Long, val modified: Long)

    /**
     * Prepares to receive a file. Bytes go to a hidden staging folder first, so a dropped transfer
     * never leaves a broken file in place and can carry on where it stopped.
     */
    fun prepare(dirPath: String, name: String, size: Long, id: String, modified: Long): Incoming {
        if (size < 0 || !id.matches(Regex("[0-9a-f]{16,64}"))) throw BridgeException("bad_request", "Bad transfer")
        val dir = resolve(dirPath)
        if (!dir.isDirectory && !dir.mkdirs()) throw BridgeException("denied", "Couldn't open that folder on the phone")
        val staging = staging(volumeRoot(dir)).apply { mkdirs() }
        val part = File(staging, "$id.part")
        if (part.length() > size) part.delete()
        val offset = part.length()
        if (staging.usableSpace < size - offset) throw BridgeException("no_space", "Not enough space on the phone")
        return Incoming(part, File(dir, cleanName(name)), offset, size, modified)
    }

    fun finish(incoming: Incoming): File {
        if (incoming.part.length() != incoming.size) throw IOException("Incomplete file")
        synchronized(this) {
            val dir = incoming.target.parentFile!!
            val target = unique(dir, incoming.target.name)
            if (!incoming.part.renameTo(target)) throw BridgeException("denied", "Couldn't save to that folder")
            if (incoming.modified > 0) target.setLastModified(incoming.modified)
            index.onReceived(target)
            return target
        }
    }

    /** Clears transfers abandoned more than a week ago. */
    fun cleanStaging() {
        val cutoff = System.currentTimeMillis() - 7L * 24 * 3600 * 1000
        volumes().forEach { v -> staging(v.root).listFiles()?.filter { it.name.endsWith(".part") && it.lastModified() < cutoff }?.forEach { it.delete() } }
    }

    private fun staging(root: File) = File(root, "AndroidConnect/.incoming")

    private fun cleanName(name: String): String {
        val cleaned = name.replace(Regex("[/\\\\\\u0000-\\u001f:*?\"<>|]"), "_").trim()
        return if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") "Untitled" else cleaned
    }

    private fun unique(dir: File, name: String): File {
        var candidate = File(dir, name)
        val dot = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
        var n = 1
        while (candidate.exists()) candidate = File(dir, "${name.substring(0, dot)} (${n++})${name.substring(dot)}")
        return candidate
    }

    companion object { const val MAX_TREE = 20_000 }
}

/** Copies exactly [count] bytes, or throws. */
inline fun copyExactly(input: InputStream, out: java.io.OutputStream, count: Long, onBytes: (Int) -> Unit) {
    val buf = ByteArray(Wire.BUFFER)
    var left = count
    while (left > 0) {
        val n = input.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
        if (n < 0) throw IOException("Stream ended early")
        out.write(buf, 0, n)
        left -= n
        onBytes(n)
    }
}
