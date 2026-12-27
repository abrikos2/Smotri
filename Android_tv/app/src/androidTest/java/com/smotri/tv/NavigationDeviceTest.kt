package com.smotri.tv

import android.view.KeyEvent.*
import kotlinx.coroutines.flow.first
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.Assume.assumeTrue

/** This suite runs only in the isolated application variant, with no viewer accounts. */
@RunWith(AndroidJUnit4::class)
class NavigationDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val down = KEYCODE_DPAD_DOWN
    private val up = KEYCODE_DPAD_UP
    private val right = KEYCODE_DPAD_RIGHT
    private val ok = KEYCODE_DPAD_CENTER
    private val back = KEYCODE_BACK

    @Before fun isolate() {
        assumeTrue(instrumentation.targetContext.packageName == "com.smotri.tv.uitest")
    }

    private fun expect(text: String, timeout: Long = 5500) {
        val deadline = android.os.SystemClock.elapsedRealtime() + timeout
        var shown: List<String>
        do {
            // LazyColumn can replace all semantics nodes without replacing its window.
            if (android.os.Build.VERSION.SDK_INT >= 35) instrumentation.uiAutomation.clearCache()
            val root = instrumentation.uiAutomation.rootInActiveWindow
            shown = buildList {
                fun visit(node: android.view.accessibility.AccessibilityNodeInfo) {
                    if (!node.refresh()) return
                    node.text?.toString()?.let { add(it) }
                    node.contentDescription?.toString()?.let { add(it) }
                    for (i in 0 until node.childCount) node.getChild(i)?.let { visit(it) }
                }
                if (root != null) visit(root)
            }
            if (shown.any { text in it }) return
            android.os.SystemClock.sleep(120)
        } while (android.os.SystemClock.elapsedRealtime() < deadline)
        fail("Missing TV label $text. Visible ${shown.filter { it.length < 45 && it.none(Char::isDigit) }.take(12)}")
    }

    private fun keys(vararg values: Int) {
        for (key in values) {
            instrumentation.sendKeyDownUpSync(key)
            instrumentation.waitForIdleSync()
            android.os.SystemClock.sleep(if (key == back || key == ok) 475 else 190)
        }
    }

    private fun screen(block: () -> Unit) {
        ActivityScenario.launch(MainActivity::class.java).use {
            expect("Главная")
            block()
        }
    }

    @Test fun providerMenusPhoneCancelAndBackRestoreFocus() = screen {
        keys(down, down, right, ok)
        expect("Войти с телефона или ПК")
        keys(ok)
        expect("Войти по коду")
        keys(down, ok)
        expect("Код входа")
        keys(ok)
        expect("Получить новый код")
        expect("Код входа")
        keys(down, ok)
        expect("Войти по коду")
        keys(back, down, ok)
        expect("Ввести логин и пароль на ТВ")
        assertFalse(device.hasObject(By.textContains("Войти по коду")))
        keys(back, down, ok)
        expect("Ввести ключ на ТВ")
        keys(back, down, ok)
        expect("Код входа")
        keys(back, back)
        expect("НАСТРОЙКИ")
    }

    @Test fun tvPlaybackSettingsAndNestedPanels() = screen {
        keys(down, down, right, down, ok)
        expect("Следующая серия автоматически")
        keys(down, down, ok)
        expect("1,25×")
        keys(back, down, ok)
        expect("озвучек")
        keys(back, down, ok)
        expect("плееров")
        keys(back, down, ok)
        expect("Растянуть")
        keys(back, down, ok)
        expect("Ввести ключ")
        keys(back, down, ok)
        expect("Отмена")
        keys(back, back)
        expect("НАСТРОЙКИ")
    }

    @Test fun catalogFilterNavigation() = screen {
        keys(up, right, ok)
        expect("Все годы")
        keys(up, ok)
        expect("Год")
        keys(back, right, ok)
        expect("Сезон")
        keys(back, right, ok)
        expect("Жанр")
        keys(back, right, ok)
        expect("Сортировка")
        keys(back, right, ok)
        expect("Статус")
        keys(back, back)
        expect("Главная")
    }

    @Test fun searchValidationAndResults() = screen {
        keys(up, ok)
        expect("Поиск аниме")
        val field = device.wait(Until.findObject(By.clazz("android.widget.EditText")), 3500)
        assertNotNull(field)
        if (device.hasObject(By.pkg("com.google.android.inputmethod.latin"))) keys(back)
        field.text = "Ao"
        expect("Введите не менее трёх символов")
        field.text = "Aoashi"
        expect("Аой Ашито", 20000)
    }

    @Test fun localFavoriteFromDetailsAppearsInWatchingAndCanBeRemoved() = screen {
        kotlinx.coroutines.runBlocking {
            val library = com.smotri.tv.db.AppDataStore.library
            library.favorites().first().forEach { library.remove(it.card.source, it.card.id) }
        }
        keys(right)
        expect("Самое актуальное", 12000)
        android.os.SystemClock.sleep(2400)
        keys(ok)
        expect("ДОБАВИТЬ В ИЗБРАННОЕ", 20000)
        expect("СМОТРЕТЬ", 20000)
        keys(right, ok)
        expect("УБРАТЬ ИЗ ИЗБРАННОГО")
        keys(back, back, down, right, down)
        expect("Избранное")
        keys(ok)
        expect("УБРАТЬ ИЗ ИЗБРАННОГО", 15000)
        expect("СМОТРЕТЬ", 15000)
        keys(right, ok)
        expect("ДОБАВИТЬ В ИЗБРАННОЕ")
    }
}
