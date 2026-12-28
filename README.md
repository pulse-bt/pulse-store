# Pulse Store – установка Pulse

Приложение для iPhone и Android. На Android оно скачивает [Pulse](https://github.com/pulse-bt/pulse), ставит и обновляет, сертификаты не нужны. На iPhone приложение, которое скачивает [Pulse](https://github.com/pulse-bt/pulse), подписывает его твоим сертификатом прямо на телефоне и ставит. Так же ставит свои IPA и приложения из релизов на GitHub.

[![Версия](https://img.shields.io/github/v/release/pulse-bt/pulse-store?label=версия&color=5865b8)](https://github.com/pulse-bt/pulse-store/releases)
[![Сборка](https://github.com/pulse-bt/pulse-store/actions/workflows/build.yml/badge.svg)](https://github.com/pulse-bt/pulse-store/actions/workflows/build.yml)

## Скачать

* [iPhone с iOS 16 и новее](https://github.com/pulse-bt/pulse-store/releases/latest) (`PulseStore-unsigned.ipa`)
* [Android 8 и новее](https://github.com/pulse-bt/pulse-store/releases/latest) (`PulseStore-Android.apk`), начиная с версии 2.0

В первый раз стор нужно подписать своим сертификатом в другом приложении. Начиная с версии 1.1.0 дальше он обновляет себя сам.

## Как он работает

* **Сертификат** (`.p12` и `.mobileprovision`) хранится в Keychain этого iPhone и никуда не отправляется. Пароль не сохраняется.
* **Установка**: телефон отдаёт подписанный файл сам себе через `127.0.0.1`. Сервер Pulse возвращает только короткий манифест, без которого iOS не ставит приложения: видит имя, версию и ID приложения.
* **Бета-версии** по умолчанию выключены (Настройки → Для смелых). Это релизы GitHub с пометкой Pre-release: сами они не скачиваются, и стор честно пишет, что в них ещё не проверено.
* **Чужие приложения**: только те, что авторы сами выкладывают в релизы на GitHub. Файлы, защищённые App Store, стор не подписывает.

## Сборка

`cd ios && xcodegen generate`, дальше Xcode. Для тестов сначала `bash Tests/make-fixtures.sh`.

## Лицензия

MIT, текст [здесь](LICENSE). Подпись: [zsign](https://github.com/zhlynn/zsign) (MIT) и [OpenSSL](https://www.openssl.org) (Apache 2.0).
