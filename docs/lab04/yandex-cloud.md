# ЛР4 в Yandex Cloud

Ветка `lab_04`, каталог `distributed-systems-lab-04`, зональный кластер `rsoi-lab04` в `ru-central1-a`. Для мастера выделены роли `k8s.clusters.agent` и `vpc.publicAdmin`, для узлов — `container-registry.images.puller`. Рабочие узлы выходят в интернет через NAT. Приложение доступно через Traefik. Балансировщик контроллера принимает HTTP на порту 80, сервисы лабораторной имеют тип ClusterIP.

## Подключение из PowerShell 7

```powershell
$env:KUBECONFIG = "$HOME\.kube\lab04-yc.kubeconfig"
$env:PATH = "$env:LOCALAPPDATA\Programs\yc-lab04;$PWD\.runtime\lab04-tools\windows-amd64;$env:PATH"
yc managed-kubernetes cluster get-credentials rsoi-lab04 --external --kubeconfig $env:KUBECONFIG --context-name lab04-yc
kubectl --context lab04-yc get nodes
kubectl --context lab04-yc -n ingress get svc traefik
kubectl --context lab04-yc -n lab04 get deploy,sts,svc,ingress,pvc
helm --kube-context lab04-yc -n lab04 list
```

Для первого развёртывания используйте [настройки контроллера](../../deploy/values/traefik-yc.yaml) с Helm chart traefik/traefik 43.4.0, релиз traefik в namespace ingress. Создайте namespace lab04 и выполните `./scripts/bootstrap-lab04.ps1 -Context lab04-yc`. При повторном запуске сохраняйте Secret и PVC.

## GitHub Actions

В окружении `lab04` хранятся DOCKERHUB_TOKEN, KUBE_SERVER, KUBE_CA_B64 и временный KUBE_TOKEN от lab04-deployer. Репозиторий использует переменные DOCKERHUB_USERNAME, LAB04_INGRESS_CLASS=traefik, LAB04_KUBECTL_VERSION, LAB04_STORAGE_CLASS и PUBLIC_BASE_URL с адресом балансировщика. Для публикации включите LAB04_DEPLOY_ENABLED=true перед push в lab_04. После прогона выключите флаг. Перед новым деплоем обновите токен и проверьте внешний адрес.

Autograding собирает и тестирует образы в k3d. Задание deploy публикует эти образы в Docker Hub с тегом SHA коммита, устанавливает пять Helm-релизов и выполняет проверку через публичный Ingress. В конце облачного задания проверьте пять папок Newman и результат 10/10. Используйте только тестовые данные.

После защиты проверьте расходы. При остановке кластера диски, IP и балансировщики могут оставаться платными. [Тарификация Yandex Cloud](https://yandex.cloud/ru/docs/managed-kubernetes/pricing).
