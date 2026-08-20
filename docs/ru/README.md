# HLS-Converter

[🇺🇸 English](../../README.md)

Набор инструментов на PowerShell 7 для конвертации медиафайлов в HLS и, при необходимости, загрузки результата в MinIO или Yandex Object Storage.

## Статус

Репозиторий структурирован под локальные workflow на Windows + PowerShell 7. Публичные entrypoint-скрипты:

- `Convert.HardSub.ps1` только для конвертации
- `Convert.Single.ps1` для конвертации + синхронной загрузки
- `Convert.Queue.ps1` для пакетной обработки + фоновых загрузок по очереди

## Требования

- Windows
- PowerShell 7 (`pwsh`)
- `ffmpeg`
- `ffprobe`
- `mc.exe` для workflow с MinIO
- `yc` CLI для workflow с Yandex Object Storage
- Pester для тестов
- PSScriptAnalyzer для lint-проверок

## Быстрый старт

Конвертация одного файла без загрузки:

```powershell
pwsh ./Convert.HardSub.ps1 `
  -NameMovie demo-show `
  -SourcePath 'D:\media\episode01.mkv' `
  -OutputPath 'D:\out\episode01' `
  -TranscodeAc3ToAac `
  -S3Storage minio `
  -MediaType series `
  -BucketName example-media `
  -StorageAlias media `
  -DryRun `
  -NonInteractive
```

Конвертация и загрузка одного файла:

```powershell
pwsh ./Convert.Single.ps1 `
  -NameMovie demo-show `
  -SourcePath 'D:\media\episode01.mkv' `
  -OutputPath 'D:\out\episode01' `
  -TranscodeAc3ToAac `
  -S3Storage minio `
  -MediaType series `
  -BucketName example-media `
  -StorageAlias media `
  -NonInteractive
```

Обработка очереди:

```powershell
pwsh ./Convert.Queue.ps1 `
  -FirstVideoPath 'D:\media\episode01.mkv' `
  -OutputPath 'D:\out\episode01' `
  -NameMovie demo-show `
  -TranscodeAc3ToAac `
  -S3Storage minio `
  -MediaType series `
  -BucketName example-media `
  -StorageAlias media
```

## Конфигурация

Публичные скрипты явно принимают параметры, связанные с хранилищем:

- `-S3Storage`: `minio`, `yandex`, `1` или `2`
- `-BucketName`: имя bucket в object storage, используется для целей Yandex
- `-StorageAlias`: alias/prefix для MinIO, используется в целях `mc.exe`
- `-ExpireDays`: окно expiration metadata, используемое storage-helper'ами
- `-MinioClientExecutablePath`: явный путь до `mc.exe`
- `-ExternalAudioIndex`: ffprobe stream index дорожки, которую нужно взять из внешнего аудиофайла; если параметр не задан, в интерактивном режиме дорожки выводятся списком с запросом выбора (файл с одной дорожкой берётся как есть), а в non-interactive выбирается предпочтительная дорожка (5.1, затем stereo, затем первая)
- `-TranscodeAc3ToAac`: явный opt-in для перекодирования выбранной AC3-дорожки в AAC вместо сохранения текущего поведения с copy AC3, когда это возможно
- `-UseAbr`: opt-in только для movie; включает adaptive bitrate — исходное разрешение плюс до 2 более низких ступеней (из лестницы 2160/1440/1080/720/480/360) в виде одного multi-variant HLS master playlist, где аудио вмуксовано в каждый вариант (самодостаточные варианты для плееров VRChat/AVPro); для series/music игнорируется, а если для источника нет более низкой ступени — ABR отключается с предупреждением

Необязательные переменные окружения:

- `HLS_BUCKET_NAME`
- `HLS_STORAGE_ALIAS`
- `HLS_MINIO_CLIENT_PATH`

## Архитектура

- `Modules/Hls-Converter.psm1` содержит публичные orchestration-workflow и общую логику prompt'ов.
- `Modules/Media-Storage.psm1` содержит построение storage-плана и выполнение загрузки.
- `Modules/Upload-Queue.psm1` управляет фоновыми job'ами загрузки.
- `Modules/Minio-Utilities.psm1`, `Modules/YandexS3.psm1` и `Modules/Path-Utilities.psm1` содержат provider- и path-helper'ы.

Entry point-скрипты намеренно оставлены тонкими обёртками над функциями модулей.

## Тестирование

Запуск Pester из корня репозитория:

```powershell
Invoke-Pester -Path .\Tests
```

В Pester suite также входит проверка `PSScriptAnalyzer` для `Convert.*.ps1` и `Modules/*.psm1`.
Перед локальным запуском установите оба тестовых модуля:

```powershell
Install-Module Pester -Scope CurrentUser
Install-Module PSScriptAnalyzer -Scope CurrentUser
```

GitHub Actions явно подготавливает `ffprobe` на раннере `windows-2025` перед запуском suite. Для локальной разработки `ffmpeg` и `ffprobe` по-прежнему должны быть доступны в `PATH`.

Текущее автоматизированное покрытие в основном проверяет:

- относительную загрузку модулей
- построение storage-плана
- вызов MinIO-процессов
- поведение очереди загрузки
- общий single-item orchestration
- логику конвертации, использующую внутреннюю обёртку над `ffprobe`, которая мокается в unit-тестах

## Заметки

- Non-interactive mode является основным путём для автоматизации.
- Интерактивные prompt'ы всё ещё поддерживаются для локального/ручного использования.
- Dry-run mode полезен для проверки ffmpeg- и upload-команд до реального выполнения.
