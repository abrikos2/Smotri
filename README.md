# Smotri

Smotri объединяет каталог аниме, избранное и историю просмотров из AniLiberty, AnimeGO и YummyAnime. На Mac используется AVPlayer, на Android TV — Media3. Если для тайтла доступно несколько постеров, приоритет получает AniLiberty.

## Установка

| Платформа | Скачать последнюю версию | Требования |
| --- | --- | --- |
| Android TV | [Smotri-Android-TV.apk](https://github.com/abrikos2/Smotri/releases/latest/download/Smotri-Android-TV.apk) | Android TV 8.0 или новее |
| macOS | [Smotri.dmg](https://github.com/abrikos2/Smotri/releases/download/v1.1.4/Smotri.dmg) | Apple Silicon, macOS 27.2 или новее |

Откройте APK через файловый менеджер на ТВ или установите его с компьютера. Для установки через ADB включите сетевую отладку, подставьте адрес приставки и выполните команды из папки с APK.

```sh
TV=192.168.1.50:5555
adb connect "$TV"
adb -s "$TV" install -r Smotri-Android-TV.apk
adb -s "$TV" shell am start -n com.smotri.tv/.MainActivity
```

В [UniversalTV](https://github.com/abrikos2/UniversalTV) 2.5.1 и новее выделите Smotri в верхнем ряду, нажмите ↑ и выберите карточку для продолжения серии. Smotri для Android TV с версии 1.1.4 передаёт лаунчеру локальную историю без скрытых записей.
Для перемещения используйте стрелки пульта, для выбора — OK, для возврата — «Назад». Если на устройстве установлена отладочная сборка с другой подписью, Android не сможет обновить её этим APK. При удалении приложения локальные данные будут потеряны.

На Mac откройте DMG и перетащите Smotri в «Программы». Сборка подписана локально и не проходила нотариализацию Apple.

Публичный ключ приложения YummyAnime встроен в обе версии. При желании можно указать собственный ключ или вернуться к встроенному. Для синхронизации личной истории войдите в свой аккаунт.

[История релизов и контрольные суммы](https://github.com/abrikos2/Smotri/releases)

## Сборка

### Android TV

Откройте [Android_tv](Android_tv/) в Android Studio с установленными Android SDK 35 и JDK 17 или новее. Для сборки и запуска модульных тестов из корня репозитория выполните

```sh
cd Android_tv
./gradlew assembleDebug testDebugUnitTest
```

Отладочный APK появится в `app/build/outputs/apk/debug/`. Команда `./gradlew assembleRelease` собирает неподписанный APK. Для распространения подпишите его своим ключом и сохраните ключ для следующих обновлений.

### macOS

Откройте [MacOS/Smotri.xcodeproj](MacOS/Smotri.xcodeproj/) в Xcode и выберите схему Smotri и My Mac. Подробнее о [сборке DMG](MacOS/BUILD.md) и [управлении на Mac](MacOS/README.md).
