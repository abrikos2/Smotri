# SmotriTV — Android TV Port Guidelines

## Source Reference
- Исходный проект на Swift/macOS находится в соседней директории `MacOS`.
- Перед реализацией API-клиентов, парсеров и плеера обязательно изучи `MacOS/API_ANALYSIS.md`, `MacOS/PLAYBACK_RESEARCH.md` и исходники в `MacOS/Smotri`

## Tech Stack (Strict)
- Language: Kotlin (Coroutines + Flow).
- UI: Jetpack Compose for TV (`androidx.tv:tv-material`, `androidx.tv:tv-foundation`). Не использовать устаревший Leanback XML.
- Video Player: AndroidX Media3 (`media3-exoplayer`, `media3-exoplayer-hls`, `media3-ui`).
- Networking: Ktor Client (OkHttp engine) или Retrofit + OkHttp + Kotlinx Serialization.
- Images: Coil (с дисковым кэшированием и приоритетом постеров AniLiberty).
- Local Storage: Room (история, избранное, кэш) + DataStore (настройки и токены).

## Android TV Specifics
- `AndroidManifest.xml` обязан содержать `<uses-feature android:name="android.software.leanback" android:required="true" />`, `<uses-feature android:name="android.hardware.touchscreen" android:required="false" />` и категорию `android.intent.category.LEANBACK_LAUNCHER`.
- Весь интерфейс проектируется под 10-foot UI и управление только с D-pad (стрелки, OK, Back).
- Обязательна явная визуальная индикация фокуса (масштабирование/рамка карточки) и корректная работа `FocusRequester`.

## Build & Verification
- После каждого этапа изменений запускай `./gradlew assembleDebug` внутри папки `Android_tv/`:
    cd Android_tv && ./gradlew assembleDebug
  Исправь все ошибки компиляции перед переходом к следующему этапу.
- Убедись, что `local.properties` содержит корректный путь к Android SDK (например, `sdk.dir=/Users/<user>/Library/Android/sdk`), а не путь к java-бинарнику.
- Перед сборкой установите JDK 17+ (требуется для AGP 8.7+).


# Правила автономной работы агента

1. **Никогда не проси пользователя выполнить команды в терминале или править файлы вручную.** Если нужно создать или исправить `local.properties`, установить зависимости, поправить пути или запустить сборку — делай это сам через инструмент `bash`.
2. **Не задавай уточняющих вопросов по очевидным техническим деталям.** Если путь к Android SDK стандартный (`/Users/<user>/Library/Android/sdk`), проверяй его наличие через `bash` и прописывай самостоятельно.
3. **Цикл самопроверки до победного:** после любых изменений в коде самостоятельно запускай сборку (`cd Android_tv && ./gradlew assembleDebug` или сборку Xcode). Если сборка падает с ошибкой — читай лог, исправляй код и перезапускай сборку до тех пор, пока она не завершится со статусом `BUILD SUCCESSFUL`.
4. **Проверка на эмуляторе:** если запущен Android-эмулятор (`adb devices`), самостоятельно устанавливай собранный APK (`adb install -r ...`) и проверяй отсутствие крашей в `adb logcat`.
