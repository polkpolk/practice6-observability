# Практика 6. Наблюдаемость

Prometheus собирает и хранит метрики с интервалом 15 секунд. Grafana читает их через источник `practice6-prometheus` и отправляет события в канал Mattermost `ops-alerts`. Prometheus вычисляет шесть правил локально. Уведомления отправляет только Grafana, чтобы исключить второй маршрут для той же аварии.

## Окружение

- Windows x64, Docker Desktop в режиме Linux/WSL2, PowerShell 7.
- Docker-сети `radkov-docker-practice_app_net` и `pr4-mattermost_mattermost_network` должны существовать. PostgreSQL приложения доступен как `db:5432/appdb`, Mattermost — как `mattermost:8065`.
- `private/stack.json` рабочего стенда находится за пределами Git. При запуске передайте `GRAFANA_PASSWORD`, `PG_EXPORTER_PASSWORD` и `MATTERMOST_WEBHOOK_URL` через окружение или локальный `.env`. В последнем случае для скрипта настройки роли и API-проверки соответствующие переменные также должны быть доступны в PowerShell.
- Укажите внутренний URL входящего вебхука с маршрутом `/hooks/` и секретным идентификатором. Вебхук привязан к каналу. Grafana 11.1 отправляет сообщение через совместимый приёмник Slack, который понимает Mattermost.
- cAdvisor использует пространства cgroup хоста, Docker и containerd sockets и читаемые пути Linux VM. Монтирование сокета с флагом `ro` ограничивает файловые операции, но не команды API. Запускайте в доверенной локальной среде.
- Метрики node_exporter относятся к Linux VM Docker Desktop. Диск данных представлен `mountpoint="/var/lib"`, а счётчики интерфейсов читаются из `/proc/1/net/dev`. Node exporter и cAdvisor не используют режим privileged.
- В Quay доступен postgres_exporter v0.16.0. Для Docker Engine 29 и containerd image store используется cAdvisor v0.60.5 из официального GHCR.

## Запуск и проверка

```powershell
./scripts/setup-postgres.ps1
./scripts/monitoring.ps1 PromConfig
./scripts/monitoring.ps1 PromRules
./scripts/monitoring.ps1 ComposeConfig
./scripts/monitoring.ps1 Deploy
./scripts/monitoring.ps1 PromVerify
./scripts/monitoring.ps1 GrafanaVerify
```

Prometheus доступен на `http://127.0.0.1:9090`, Grafana — на `http://127.0.0.1:3000`. Экспортёры доступны в Docker-сети. PostgreSQL считается доступным при `pg_up=1`, а `up{job="postgres"}` отражает доступность самого экспортёра. Для остановки стенда выполните `./scripts/monitoring.ps1 Stop` с теми же переменными окружения.

## Каталоговые дашборды

| JSON | Источник | Адаптация |
| --- | --- | --- |
| `node.json` | [1860, редакция 46](https://grafana.com/grafana/dashboards/1860/) | UID и путь диска данных Docker Desktop |
| `containers.json` | [14282, редакция 1](https://grafana.com/grafana/dashboards/14282/) | UID и переменные cAdvisor. ID 11003 в каталоге относится к Metasploit. |
| `postgres.json` | [9628, редакция 8](https://grafana.com/grafana/dashboards/9628/) | UID, выбор контейнерной БД, удаление Kubernetes-селекторов и сводные панели `pg_up`, подключений и транзакций |

## CI/CD

Workflow запускается для ветки `monitoring` на Windows self-hosted runner с меткой `practice6-observability`. На runner должен быть доступен Docker Desktop и PowerShell 7. В GitHub Secrets задаются три одноимённые переменные. Выполняются обе проверки promtool, проверка Compose, идемпотентный запуск и проверки HTTP API. Контейнеры с неизменённой конфигурацией и именованные тома сохраняются между запусками с той же рабочей папкой runner.
