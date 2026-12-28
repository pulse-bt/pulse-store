package com.pulsebt.android

import android.content.Intent
import android.net.Uri
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Needs the throwaway server and the echo bot from messenger/test (see .github/workflows/messenger-test.yml) */
@RunWith(AndroidJUnit4::class)
class ChatTest {
    private val tools = InstrumentationRegistry.getInstrumentation()
    private val app = tools.targetContext.applicationContext as PulseApplication
    private val store get() = app.store
    private val screen = UiDevice.getInstance(tools)
    private val bot = "echobot"

    private fun <T> main(work: () -> T): T {
        var out: Result<T>? = null
        tools.runOnMainSync { out = runCatching(work) }
        return out!!.getOrThrow()
    }

    private fun wait(what: String, seconds: Int = 90, ready: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + seconds * 1000
        while (!main(ready)) {
            if (SystemClock.elapsedRealtime() > end) {
                shot("failed")
                fail("Не дождались: $what")
            }
            Thread.sleep(200)
        }
    }

    private fun back(kind: String) = store.messages[bot].orEmpty().lastOrNull { !it.mine && it.kind == kind }
    private fun shot(name: String) { screen.executeShellCommand("screencap -p /sdcard/Download/$name.png") }
    private fun film(name: String) = File(app.cacheDir, "$name.mp4").also { target ->
        tools.context.assets.open("$name.mp4").use { input -> target.outputStream().use { input.copyTo(it) } }
    }
    private fun tap(label: String) {
        val button = screen.wait(Until.findObject(By.desc(label)), 10_000)
        if (button == null) shot("failed")
        assertNotNull("Нет кнопки: $label", button)
        button.click()
    }

    @Test
    fun everythingComesBack() {
        listOf("CAMERA", "RECORD_AUDIO", "POST_NOTIFICATIONS", "BLUETOOTH_SCAN", "BLUETOOTH_ADVERTISE", "BLUETOOTH_CONNECT").forEach {
            screen.executeShellCommand("pm grant ${app.packageName} android.permission.$it")
        }
        main { store.auth.register("android@x.test", "secret1", "", "androiduser", "Марк", store.mesh.crypto.publicKeyBase64, store::signedIn) }
        wait("подключение") { store.relay.isConnected }
        main { store.open(bot) }

        // A file of several pieces, the last one incomplete
        val data = ByteArray(2_600_000) { (it * 31 shr 3).toByte() }
        val file = File(app.cacheDir, "plan.bin").apply { writeBytes(data) }
        main { store.sendDocument(bot, Uri.fromFile(file), 0, null) }
        wait("файл назад") { back("file")?.let(store::isHere) == true }
        assertArrayEquals(data, store.mediaFile(main { back("file")!!.id }).readBytes())
        assertTrue(main { store.messages[bot]!!.first().status >= Status.SENT })

        main { store.sendSticker(bot, 0, 0, null); store.sendSticker(bot, 1, 0, null) }
        wait("стикер назад") { back("sticker")?.sticker == 1 }

        main { store.sendVideo(bot, Uri.fromFile(film("wide")), 0, null) }
        wait("видео назад") { back("video")?.let(store::isHere) == true }
        val video = main { back("video")!! }
        assertNotNull(video.preview)
        assertEquals(3.0, video.duration, 0.5)

        // Bigger than the automatic limit: waits for a tap
        val big = File(app.cacheDir, "big.bin").apply { outputStream().use { out -> repeat(21) { n -> out.write(ByteArray(1 shl 20) { n.toByte() }) } } }
        main { store.sendDocument(bot, Uri.fromFile(big), 0, null) }
        wait("большой файл назад") { back("file")!!.info!!.size == big.length() }
        assertTrue(main { !back("file")!!.ready })
        main { store.download(bot, back("file")!!.id) }
        wait("большой файл скачан") { store.isHere(back("file")!!) }
        assertArrayEquals(big.readBytes(), store.mediaFile(main { back("file")!!.id }).readBytes())

        // Notes stay on the phone
        main { store.sendText(ChatStore.SAVED, "Код от домофона: спросить", 0, null); store.forward(video, ChatStore.SAVED) }
        wait("заметки") { store.messages[ChatStore.SAVED].orEmpty().size == 2 }
        assertTrue(main { store.messages[ChatStore.SAVED]!!.all { it.status == Status.READ && it.ready } })

        // Screens
        fun show(chat: String?) = app.startActivity(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra("chat", chat))
        show(bot)
        Thread.sleep(15_000)
        shot("chat")
        tap("Стикеры")
        Thread.sleep(4_000)
        shot("stickers")
        tap("Записать кружок")
        Thread.sleep(6_000)
        shot("circle")
        tap("Сменить")
        Thread.sleep(4_000)
        tap("Отправить")
        wait("кружок назад") { back("circle")?.let(store::isHere) == true }
        assertTrue("${back("circle")!!.duration}", main { back("circle")!!.duration } > 4)
        Thread.sleep(1_500)
        shot("circle-sent")
        show(ChatStore.SAVED)
        Thread.sleep(2_000)
        shot("saved")
        tap("Назад")
        Thread.sleep(1_500)
        shot("list")
    }
}
