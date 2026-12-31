package com.connect.androidconnect.core

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.concurrent.thread

/**
 * Runs the pretend phone for the Mac side to test against (see scripts/test_mac_link.sh).
 * Commands on stdin: allow, deny, ignore, forget, push <json>, share <file>, stop, start, quit
 */
fun main(args: Array<String>) {
    var phone = TestPhone(File(args[0]).canonicalFile.apply { mkdirs() }, File(args[1]), args[2].toInt())
    phone.server.start()
    println("READY ${phone.server.boundPort}")
    while (true) {
        val line = readlnOrNull() ?: break
        val (cmd, rest) = line.split(" ", limit = 2).let { it[0] to it.getOrElse(1) { "" } }
        when (cmd) {
            "allow" -> phone.allow = true
            "deny" -> phone.allow = false
            "ignore" -> phone.allow = null
            "forget" -> phone.trust.all().forEach { phone.trust.forget(it.id); phone.server.disconnect(it.id) }
            "push" -> phone.server.push(JSONObject(rest))
            "share" -> File(rest).let { f ->
                phone.shares["s1"] = Shared(f.name, f.length()) { f.inputStream() }
                phone.server.push(JSONObject().put("type", "share").put("items", JSONArray().put(JSONObject().put("id", "s1").put("name", f.name).put("size", f.length()))))
            }
            "stop" -> phone.server.stop()
            "start" -> { phone = TestPhone(phone.root, File(args[1]), args[2].toInt()); phone.server.start() }
            "code" -> println("CODE ${phone.pairs.lastOrNull()?.code}")
            "events" -> println("EVENTS ${JSONArray(phone.events)}")
            "quit" -> break
        }
        println("DONE $cmd")
    }
    thread { phone.server.stop() }.join(2000)
    System.exit(0)
}
