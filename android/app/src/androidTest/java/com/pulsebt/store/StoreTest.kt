package com.pulsebt.store

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.util.regex.Pattern

@RunWith(AndroidJUnit4::class)
class StoreTest {
    private val tools = InstrumentationRegistry.getInstrumentation()
    private val app = tools.targetContext.applicationContext
    private val screen = UiDevice.getInstance(tools)
    private fun shot(name: String) { screen.executeShellCommand("screencap -p /sdcard/Download/$name.png") }
    private fun main(work: () -> Unit) = tools.runOnMainSync(work)
    private fun tap(text: String, seconds: Long = 20) {
        val found = screen.wait(Until.findObject(By.text(Pattern.compile(text, Pattern.CASE_INSENSITIVE))), seconds * 1000)
        if (found == null) shot("failed")
        assertNotNull("Нет: $text", found)
        found.click()
    }

    private val json = """[
        {"tag_name":"v6.2.0","draft":false,"prerelease":false,"body":"- Стикеры","assets":[{"name":"P.ipa","size":1,"browser_download_url":"https://x.y/P.ipa"},{"name":"P.apk","size":5,"digest":"sha256:ab","browser_download_url":"https://x.y/P.apk"}]},
        {"tag_name":"v7.0.0-beta.2","draft":false,"prerelease":true,"body":"- Звонки\n## Ещё не проверено\n- Звук","assets":[{"name":"P.apk","size":5,"digest":null,"browser_download_url":"https://x.y/P.apk"}]},
        {"tag_name":"v9.0.0","draft":false,"prerelease":false,"body":null,"assets":[{"name":"P.apk","size":5,"browser_download_url":"http://x.y/P.apk"}]}]""".replace("- Звонки\n## Ещё не проверено\n", "- Звонки\\n## Ещё не проверено\\n")

    @Test
    fun catalog() {
        val all = Release.parse(json)
        assertEquals(listOf("7.0.0-beta.2", "6.2.0"), all.map { it.version })
        assertEquals("7.0.0, бета 2", all[0].title)
        assertEquals(listOf("Звонки") to listOf("Звук"), all[0].parts)
        assertEquals("ab", all[1].sha256)
        assertTrue(Release.isNewer("7.0.0", "7.0.0-beta.2")); assertFalse(Release.isNewer("7.0.0-beta.2", "7.0.0"))
        assertTrue(Release.isNewer("7.0.0-beta.10", "7.0.0-beta.2")); assertTrue(Release.isNewer("6.10.0", "6.2.0")); assertFalse(Release.isNewer("6.2", "6.2.0"))
        assertEquals("a/b-c", Source.parse(" https://github.com/a/b-c/releases ")?.repo)
        assertNull(Source.parse("https://github.com/a/..")); assertNull(Source.parse("hello"))
    }

    /** Downloads the released Pulse and installs it the way a person does */
    @Test
    fun installsPulse() {
        screen.executeShellCommand("pm uninstall com.pulsebt.android")
        screen.executeShellCommand("appops set ${app.packageName} REQUEST_INSTALL_PACKAGES allow")
        app.startActivity(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        if (screen.wait(Until.hasObject(By.text("Установить")), 45_000) != true) {
            shot("failed")
            // Test machines share an address, and GitHub may refuse it. Only then the same list comes from the workflow
            assertTrue("GitHub не ответил, и это не ограничение", Catalog.limited)
            val list = screen.executeShellCommand("cat /data/local/tmp/releases.json")
            main { Catalog.settings.edit().putString("releases." + Source.PULSE.id, list).commit(); Catalog.start(app) }
            assertTrue(screen.wait(Until.hasObject(By.text("Установить")), 20_000) == true)
        }
        shot("apps")
        tap("Установить")
        val allow = Pattern.compile("install|установить", Pattern.CASE_INSENSITIVE)
        val question = screen.wait(Until.findObject(By.pkg(Pattern.compile(".*packageinstaller.*")).text(allow)), 120_000)
        shot("question")
        assertNotNull("Android не спросил", question)
        question.click()
        assertNotNull(screen.wait(Until.findObject(By.text("Открыть")), 90_000).also { if (it == null) shot("failed") })
        shot("installed")
        assertNotNull(app.packageManager.getLaunchIntentForPackage("com.pulsebt.android"))

        main {
            Catalog.settings.edit().putString("releases." + Source.PULSE.id, json).commit()
            Catalog.start(app)
        }
        tap("Настройки")
        assertTrue(screen.wait(Until.hasObject(By.text("Бета-версии")), 20_000) == true)
        Thread.sleep(500)
        shot("settings")
        tap("Бета-версии")
        tap("Приложения")
        assertTrue(screen.wait(Until.hasObject(By.text("Попробовать бету")), 20_000) == true)
        shot("beta")
        main { Catalog.set("betas", false) }
        Thread.sleep(500)
        assertNull(screen.findObject(By.text("Попробовать бету")))
    }
}
