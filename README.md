# ShareDocs

Приложение для macOS: отправка файлов людям по локальной сети, как AirDrop, но на любом расстоянии внутри сети. Без облака и сервера. Значок в строке меню, пункт «Send to ShareDocs» в Finder.

Состояние: файлы передаются между Маками, установщика для других людей ещё нет. План: [docs/plan.md](docs/plan.md), макеты: [docs/design.md](docs/design.md).

| Команда | Что делает |
|---|---|
| `make build` | Отладочная сборка (нужны Xcode и XcodeGen) |
| `make run` | Собрать и запустить отладочную версию, у неё своя папка `~/ShareDocs Debug` и свои люди |
| `make test` | Тесты пакета `ShareKit` |
| `make test-bonjour` | Проверка поиска в реальной локальной сети |
| `make check` | Сборка, тесты и проверка стиля |
| `make install` | Сборка для Apple silicon и Intel в `/Applications` |
