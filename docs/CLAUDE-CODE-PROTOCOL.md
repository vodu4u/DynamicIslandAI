# Claude Code: протокол для движка Claude (этап 0)

Проверено 2026-12-09 на Claude Code **2.1.335** (тот, что встроен в приложение Claude), модель Haiku, в пустой папке. Всё, что нужно по [плану](SHARED-CHAT-PLAN.md), работает. План меняется в трёх местах, они перечислены в конце.

## Запуск

```
claude -p --input-format stream-json --output-format stream-json --verbose \
       --include-partial-messages --permission-prompt-tool stdio \
       [--model <value>] [--effort <level>] [--permission-mode <mode>] \
       [--resume <session-id> [--fork-session]]
```

- Рабочая папка процесса — папка проекта.
- **Важно:** запросы разрешений приходят к нам только с `--permission-prompt-tool stdio`. Флаг `--permission-prompts host`, хоть и стоит по умолчанию, без него ничего не присылает: всё, что требует разрешения, отклоняется автоматически.
- Бинарник: `~/Library/Application Support/Claude/claude-code-fixed/a/claude.app/Contents/MacOS/claude`. Отдельного `claude` в PATH на этом Mac нет.
- Вход общий с приложением Claude (подписка Claude Pro), ключ API не нужен.

## Что мы отправляем (stdin, по строке JSON)

| Что | Сообщение |
|---|---|
| Начать | `{"type":"control_request","request_id":"req_1","request":{"subtype":"initialize"}}` |
| Сообщение | `{"type":"user","message":{"role":"user","content":"…"},"parent_tool_use_id":null,"session_id":""}` |
| Остановить | `{"type":"control_request","request_id":"…","request":{"subtype":"interrupt"}}` |
| Лимиты | `{"subtype":"get_usage"}` в `control_request` |
| Контекст | `{"subtype":"get_context_usage"}` в `control_request` |
| Ответ на разрешение | `{"type":"control_response","response":{"subtype":"success","request_id":"<из запроса>","response":{"behavior":"allow","updatedInput":{…}}}}`, или `"behavior":"deny","message":"…"` |

## Что приходит (stdout, по строке JSON)

- **`control_response`** на initialize:
  - `models`: value, displayName, description, `supportedEffortLevels` (low…max), `supportsFastMode`;
  - `account`: email, `subscriptionType` («Claude Pro»);
  - `current_permission_mode`, `commands` (слэш-команды и навыки), `claude_code_version`.
- **`system/init`**: `session_id`, `cwd`, `model`, `permissionMode`. Приходит в начале каждого хода.
- **`system/status`** (`requesting`…), **`system/thinking_tokens`**, **`system/task_summary`** (короткое «что делаю»: «Creating empty file denied.txt»). Это готовая строка для индикатора работы.
- **`stream_event`** (с `--include-partial-messages`): message_start, content_block_start, `content_block_delta` (`text_delta`), content_block_stop, message_delta, message_stop. Отсюда текст идёт потоком.
- **`assistant`**: готовое сообщение. В `content` идут блоки `text` и `tool_use` (`name`, `input`, `id`).
- **`user`** с блоками `tool_result` (`tool_use_id`, `content`, `is_error`): результат инструмента.
- **`control_request` / `can_use_tool`**: запрос разрешения. Содержит:
  - `tool_name`, `display_name`, `input`;
  - `description` («hello.txt»);
  - `permission_suggestions` (например «setMode acceptEdits на сессию»);
  - `tool_use_id`.
- **`rate_limit_event`**: `unifiedWindows.five_hour` / `seven_day`, в каждом `utilization` (0…1), `resetsAt` и `status`. Приходит в каждом ходе.
- **`system/post_turn_summary`**: `status_detail`, `needs_action`.
- **`result`**: конец хода. Содержит:
  - `subtype` (`success` или `error_during_execution`), `session_id`, `result` (текст);
  - `usage`, `total_cost_usd`, `modelUsage[…].contextWindow`;
  - `permission_denials`, `terminal_reason`.

`get_usage` отвечает `rate_limits.five_hour` / `seven_day` (`utilization`, `resets_at`), а когда есть, то и отдельными недельными лимитами по моделям (`seven_day_opus`, `seven_day_sonnet`…), плюс `subscription_type`. `get_context_usage` отвечает категориями (системный промпт, инструменты, навыки, сообщения, свободное место) и итогом.

## Поведение (проверено)

| Сценарий | Результат |
|---|---|
| Разрешить запись файла | файл создан, ход продолжился |
| Отклонить команду | Claude получил `tool_result` «The user declined.» с `is_error`, ответил «refused», `permission_denials` = 1 |
| Сообщение во время работы | **встаёт в очередь сам**: текущий ход закончился полностью, потом отдельный ход ответил на новое сообщение |
| interrupt | ход закончился `result` `error_during_execution`, `terminal_reason: aborted_streaming` |
| `--resume <id>` | тот же `session_id`, Claude помнит весь прошлый чат |
| `--resume <id> --fork-session` | новый `session_id`, история прежняя, исходный чат не тронут |
| `list_sessions` | не поддерживается (`unsupported_request`) |

## История и список чатов

- **Где:** `~/.claude/projects/<путь папки, где / заменён на ->/<session-id>.jsonl`. Сейчас 10 папок проектов, всего 494 МБ. Самый большой файл 143 МБ, поэтому читаем его с конца частями, как сделали для Codex.
- **Какие записи нужны:**
  - `user` и `assistant`: `message`, `uuid`, `parentUuid`, `timestamp`, `cwd`. Это дерево по `parentUuid`; показываем ветку от последнего листа (`last-prompt.leafUuid`).
  - **Название чата:** `custom-title.customTitle` (или `agent-name`); если их нет, первое сообщение пользователя.
  - **Режим:** `mode`, `permissionMode` у записи `user`.
- **Остальные записи пропускаем:** `attachment`, `api-request*`, `queue-operation`, `file-history-snapshot`, `data-flow-records`, `cost-state` и прочее служебное. Формат внутренний, поэтому незнакомые записи пропускаем молча.

## Что меняется в плане

1. **Send / Queue.** Очередь у Claude встроенная: сообщение во время хода просто пишется в stdin. «Send now» = interrupt, потом сразу сообщение. Отдельного «steer», как у Codex, нет.
2. **Лимиты не хуже, чем у Codex.** 5 часов и неделя приходят и в потоке (`rate_limit_event`), и по запросу (`get_usage`). Пункт «лимитов может не быть» из рисков снимается. Сбросов лимитов у Claude нет, этот блок не показываем.
3. **Индикатор работы.** `system/task_summary` уже даёт готовую строку «что Claude сейчас делает», её можно показывать в вырезе и в строке «Working…».

Остаётся риск: бинарник лежит внутри приложения Claude, путь может меняться. Ищем в нескольких местах, и версию CLI показываем в настройках.

## Этап 2: что выяснилось при написании движка

- **Свой id сессии:** `--session-id <uuid>` для нового чата и вместе с `--resume <id> --fork-session` для форка. Id известен заранее, файл появляется после первого сообщения.
- **Без перезапуска:** `set_model` (`model`), `set_permission_mode` (`mode`), `rename_session` (`title`; пишет `custom-title`). Уровень рассуждения меняется только перезапуском с `--resume` между ходами.
- **Картинки:** блок `{"type":"image","source":{"type":"base64","media_type":"image/png","data":…}}` в `content`.
- **Сессия, открытая другим процессом** (например, в приложении Claude): `--resume` молча создаёт **новую** сессию с той же историей. Двух писателей в одном файле не бывает, но чат «раздваивается».
- **Строка статуса:** `system/task_summary` → поле `detail` («Writing hello.txt», или `null`).
- **Лимиты в потоке:** `rate_limit_event.rate_limit_info.unifiedWindows.five_hour / seven_day` (`utilization` 0…1, `resetsAt` в секундах), `status` = `allowed`, когда лимит не исчерпан.
- **Результаты инструментов:** в живом потоке `user.tool_use_result`, в файле `toolUseResult`; у правок там `structuredPatch` (готовые куски diff).
- **История:** после сжатия контекста цепочка `parentUuid` обрывается, дальше идём по `logicalParentUuid`. Служебные вставки (`<system-reminder>`) идут отдельными текстовыми блоками в сообщении пользователя.
- **Команды только для чтения** (`ls`) в режиме `default` выполняются без запроса.
- **Swift:** читать вывод нескольких процессов через `FileHandle.bytes` нельзя: второй процесс молчал. Используем `readabilityHandler`.
- **Проверка-пустышка** (только `initialize`, без сообщений) файла сессии не создаёт.

## Пробные сессии

Пробные чаты этапов 0 и 2 лежали в `~/.claude/projects/-private-tmp-…-scratchpad-…`. Они перемещены в Корзину после проверки, ваши проекты не тронуты.
