# ЛР4 · Hotels Booking System · Вариант 2

[Задание](https://github.com/bmstu-rsoi/lab4-template) · [Деплой в Yandex Cloud](docs/lab04/yandex-cloud.md) · [GitHub Actions](.github/workflows/classroom.yml)

Основа — `lab_03`. Публичный трафик проходит через Ingress в Gateway. Внутренние сервисы доступны по DNS Kubernetes. Четыре релиза используют [общий Helm chart](deploy/charts/service) с разными [параметрами](deploy/values). У каждого сервиса есть liveness и readiness на `/manage/health`. Все Service имеют тип `ClusterIP`.

## Сервисы

| Сервис | Порт | База | Ответственность |
|---|---|---|---|
| **Gateway** | 8080 | — | Единая точка входа, оркестрация сценариев |
| **Loyalty Service** | 8050 | `loyalties` | Статус в программе лояльности и скидка |
| **Payment Service** | 8060 | `payments` | Операции оплаты |
| **Reservation Service** | 8070 | `reservations` | Справочник отелей и бронирования |

[PostgreSQL 16](deploy/charts/postgres) работает в StatefulSet с PVC. Для каждой базы создаётся отдельная роль с правом подключения только к своей БД. Настройки подключения берутся из Secret. SQL и тестовые данные общие с Docker Compose.

## Сценарий приёмки

[Коллекция ЛР4](v2/postman/collection.json) выполняется через Ingress. [Скрипт](scripts/test-script.sh) использует временное окружение Newman. Он изменяет число реплик `loyalty-service` и ждёт изменения доступных адресов в EndpointSlice. При ошибке скрипт пытается вернуть исходное число реплик.

| Папка | Доступность Loyalty | Что проверяется |
|---|---|---|
| `success` | Да | Поиск, создание брони со скидкой, профиль и отмена |
| `step1` | Нет | Доступность списка отелей, частичный профиль и ошибки критичных запросов |
| `step2` | Да | Восстановление лояльности и новое бронирование |
| `step3` | Нет | Отмена брони при недоступном Loyalty |
| `step4` | Да | Отложенное уменьшение счётчика, статусы брони и платежа |

При бронировании Gateway проверяет отель и скидку, создаёт оплату и бронь, затем увеличивает счётчик. При сбое запускает компенсации. При отмене сначала отменяется оплата, затем бронь. Если Loyalty временно недоступен, Gateway возвращает `204` и повторяет изменение счётчика с интервалами 10, 20, 40 и далее 60 секунд. Очередь хранится в памяти Gateway.

Повторная отмена возвращает `204`, но не уменьшает счётчик повторно. Gateway передаёт
`reservationUid` как `operationUid` изменения лояльности. Loyalty хранит применённые
операции в таблице `loyalty_operation` своей БД; запись операции и изменение счётчика
выполняются в одной транзакции под блокировкой строки пользователя. Это позволяет
повторить отмену после ошибки соседнего сервиса и защищает счётчик от одновременных отмен.

### Программа лояльности

| Бронирований | Статус | Скидка |
|---|---|---|
| 0–9 | `BRONZE` | 5 % |
| 10–19 | `SILVER` | 7 % |
| 20 и больше | `GOLD` | 10 % |

Та же таблица применяется при уменьшении счётчика, поэтому статус понижается автоматически.
Счётчик не уходит ниже нуля. Для нового пользователя запись создаётся на первом обращении
(`BRONZE`, 0 бронирований), чтобы первое бронирование не падало.

## Внешний API

Контракт — `[inst][v2] Hotels Booking System.yml` из [шаблона задания](https://github.com/bmstu-rsoi/lab4-template/tree/master/v2).

| Метод | Путь | Описание |
|---|---|---|
| `GET` | `/api/v1/hotels?page=&size=` | Список отелей с пагинацией |
| `GET` | `/api/v1/me` | Бронирования и статус лояльности |
| `GET` | `/api/v1/loyalty` | Статус в программе лояльности |
| `GET` | `/api/v1/reservations` | Все бронирования пользователя |
| `POST` | `/api/v1/reservations` | Забронировать отель |
| `GET` | `/api/v1/reservations/{reservationUid}` | Конкретное бронирование |
| `DELETE` | `/api/v1/reservations/{reservationUid}` | Отменить бронирование |

Имя пользователя передаётся заголовком `X-User-Name`. Бронирование другого пользователя
неотличимо от отсутствующего — оба дают `404`, чтобы не раскрывать чужие брони.
Нумерация страниц начинается с единицы; допустимый по OpenAPI `page=0` также возвращает
первую страницу. `pageSize` — фактическое число элементов на странице.

Ошибки: `400` — `{message, errors: [{field, error}]}`, `404` и `503` — `{message}`.
При отказе критичного сервиса Gateway возвращает `503`, как ожидает коллекция. Если недоступен Payment, при чтении брони Gateway возвращает `payment: {}`. При отказе Loyalty профиль содержит `loyalty: {}`. Межсервисные GET защищены Circuit Breaker.

## Проверки в Docker Compose

Нужны Docker Compose v2, Python 3.12, Node.js, Newman и Bash. При локальном запуске Compose порты сервисов доступны для дополнительных проверок. В Kubernetes они остаются внутри кластера. По умолчанию Compose сохраняет версию PostgreSQL 13 для томов ЛР3. В CI на пустом томе задано `POSTGRES_IMAGE=postgres:16`.

```bash
pip install -r requirements-dev.txt
npm install -g newman@6.2.3
ruff check libs services tests
mypy libs services
docker compose up --build -d --wait
INTEGRATION_DATABASE_URL=postgresql+asyncpg://postgres:postgres@127.0.0.1:5432/postgres pytest -ra
node scripts/check-regressions.cjs
bash scripts/check-fault-tolerance.sh
bash scripts/test-compose.sh v2 loyalty-service 8050
docker compose down
```

Без `INTEGRATION_DATABASE_URL` pytest пропускает тесты конкурентных операций с PostgreSQL. Они создают временную схему. Для старого тома ЛР2 см. [миграции ЛР3](postgres/migrations). Seed для приёмки содержит отель Ararat Park Hyatt Moscow по цене 10000 и пользователя Test Max со статусом GOLD, счётчиком 25 и скидкой 10%.

## Kubernetes и автопроверка

Для проверки шаблонов без кластера установите Helm 4 и выполните `bash scripts/deploy-lab04.sh check`. Режим `deploy` применяет изменения в текущем контексте kubectl. Подготовка namespace и секретов описана в [инструкции Yandex Cloud](docs/lab04/yandex-cloud.md).

GitHub Actions сначала проверяет код и дополнительные сценарии ЛР3, включая отказ Payment и Reservation. Затем на временном k3d с Traefik разворачивает собранные образы и запускает проверку ЛР4 без облачных секретов. Только после успеха и при `LAB04_DEPLOY_ENABLED=true` в ветке `lab_04` выполняются публикация в Docker Hub, деплой в облако и повторная проверка через публичный Ingress.

Для повторного прогона на уже развёрнутом кластере нужны Bash, kubectl, jq, curl, Node.js и Newman. Проверьте текущий контекст и укажите адрес именно его Ingress. Во время сценария скрипт дважды отключает Loyalty в `lab04`.

```bash
kubectl config current-context
kubectl -n lab04 get deploy,ingress
# Один раз на чистой машине
git clone --branch v1 --depth 1 https://github.com/education/autograding.git .runtime/grader
# Для локального k3d с пробросом порта 18404
BASE_URL=http://127.0.0.1:18404 node scripts/run-autograding.cjs
```

[Runner](scripts/run-autograding.cjs) вызывает исходный `education/autograding@v1` с [конфигурацией варианта 2](.github/classroom/autograding.json) и проверяет код завершения, `All tests passed`, `Points 10/10` и наличие 🦄. Запуск без Classroom доступен через `BASE_URL=http://127.0.0.1:18404 bash scripts/test-script.sh v2 loyalty-service lab04`.

## Повторный запуск в локальном Kubernetes на Windows

Нужны PowerShell 7.4 или новее для передачи бинарного потока между командами, Docker Desktop с Linux-контейнерами и поддержкой `docker save --platform`, k3d 5.8.3, kubectl, Helm 4, Git Bash, Node.js, Newman и jq в PATH. Команды выполняются из корня проекта в отдельной сессии PowerShell. Они создают кластер `lab04-check` и отдельный kubeconfig. Если этот кластер уже есть, сначала проверьте его назначение.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
New-Item -ItemType Directory -Force .runtime | Out-Null
$env:KUBECONFIG = "$PWD/.runtime/kube4.yaml"
$env:DOCKERHUB_USERNAME = 'local'
$env:IMAGE_TAG = 'verify'
$env:INGRESS_CLASS = 'traefik'
$env:BASE_URL = 'http://127.0.0.1:18404'
docker compose -p lab04 build
docker pull postgres:16
k3d cluster create lab04-check --api-port 127.0.0.1:16444 --port '127.0.0.1:18404:80@loadbalancer' --kubeconfig-update-default=false --kubeconfig-switch-context=false --timeout 4m
k3d kubeconfig get lab04-check | Set-Content -Encoding utf8NoBOM $env:KUBECONFIG
if ((kubectl config current-context) -ne 'k3d-lab04-check') { throw 'Unexpected Kubernetes context' }

$images = @('postgres:16')
foreach ($name in 'gateway','reservation-service','loyalty-service','payment-service') {
    $tag = "docker.io/local/rsoi-lab04-${name}:verify"
    docker tag "lab04-$name" $tag
    $images += $tag
}
docker save --platform linux/amd64 @images | docker exec -i k3d-lab04-check-server-0 ctr images import --platform linux/amd64 -
kubectl create namespace lab04
./scripts/bootstrap-lab04.ps1 -Context k3d-lab04-check
bash scripts/deploy-lab04.sh deploy
if (!(Test-Path .runtime/grader/dist/index.js)) {
    git clone --branch v1 --depth 1 https://github.com/education/autograding.git .runtime/grader
}
node scripts/run-autograding.cjs
```

Для повторного прогона на том же кластере достаточно задать `KUBECONFIG` и `BASE_URL` и вызвать `node scripts/run-autograding.cjs`. После проверки временный кластер вместе с его тестовым томом можно удалить командой `k3d cluster delete lab04-check`.
