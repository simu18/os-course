#import "report_style.typ": report, title-page
#show: report.with(lang: "ru")

// Ссылка на репозиторий (ветка lab-alarm).
#let repo = "https://github.com/simu18/os-course/tree/lab-alarm/lab/xv6-alarm"

#title-page(
  org: "Университет ИТМО",
  faculty: "Факультет программной инженерии и компьютерной техники",
  work: "Лабораторная работа № 3",
  topic: "XV6-21 «Alarm»",
  course: "Дисциплина «Операционные системы»",
  variant: "Задание: системные вызовы sigalarm / sigreturn в xv6 (RISC-V)",
  done-label: "Выполнил:",
  student: "Рахаман Мд Афифур",
  group: "группа P3330, ИСУ 407793",
  teacher-label: "Преподаватель:",
  teacher: "Клименков Сергей Викторович",
  city-year: "Санкт-Петербург, 2026",
)

#set page(numbering: "1", number-align: center)
#counter(page).update(2)

#outline(title: "Содержание", indent: auto, depth: 2)
#pagebreak()

= Задание

Задание курса (`doc/lab/alarm.md` в `secs-dev/xv6-riscv`): в xv6 процесс не может получить
уведомление через заданное время. `alarm` доставляет процессу сигнал через заданный интервал;
он используется для тайм-аутов, функции `sleep()` и watchdog-таймеров. Задание ссылается на
часть *Alarm* лабораторной работы «syscall» курса MIT 6.828.

Требования:
+ Добавить системный вызов `sigalarm(interval, handler)`. Через каждые `interval` тиков
  таймера процессорного времени процесса ядро должно вызывать пользовательскую функцию
  `handler`. `sigalarm(0, 0)` выключает таймер.
+ Добавить системный вызов `sigreturn()`. Обработчик вызывает его в конце, и процесс
  продолжает работу точно с места прерывания, все регистры не изменены.
+ Обработчик не должен вызываться повторно, пока он ещё выполняется.
+ Существующие тесты (`usertests`) должны проходить.

Репозиторий: #link(repo), ветка `lab-alarm`.

= Теоретические сведения

*Ловушки (traps).* Пользовательская программа попадает в ядро только через ловушку:
системный вызов (`ecall`, `scause = 8`), исключение (например, page fault) или прерывание.
При ловушке из пользовательского режима аппаратура сохраняет пользовательский `pc` в `sepc`,
переключается в режим супервизора и переходит по адресу `stvec` = `uservec` в
`kernel/trampoline.S`. `uservec` сохраняет все 31 пользовательский регистр в страницу
*trapframe* процесса, переключается на таблицу страниц ядра и вызывает `usertrap()`
(`kernel/trap.c`). Обратный путь — `prepare_return()` (записывает `trapframe->epc` в `sepc`)
и `userret`, который загружает регистры из trapframe и выполняет `sret`.

Таким образом, программа продолжает работу из состояния, записанного в trapframe. *Если ядро
изменит `trapframe->epc`, программа продолжит работу с другого адреса.* На этом построена
вся работа.

*Таймер.* У каждого ядра процессора (hart) свой таймер (`stimecmp`). `clockintr()` заказывает
следующее прерывание через 1 000 000 тактов счётчика `time`; в QEMU `time` идёт с частотой
10 МГц, поэтому один *тик* — около 0,1 с. Для таймерного прерывания `devintr()` возвращает 2.

*Системные вызовы.* Пользовательская заглушка (генерируется `user/usys.pl`) записывает
номер вызова в `a7` и выполняет `ecall`. `syscall()` берёт номер из `trapframe->a7`, вызывает
функцию из таблицы `syscalls[]` и записывает результат в `trapframe->a0`. Аргументы читаются
из `trapframe->a0`…`a5` функциями `argint()` / `argaddr()`.

= Реализация

== Устройство

#figure(
  ```
  код программы, pc = X     прерывание таймера (тик N)
        |  uservec: все регистры -> p->trapframe
        v
  usertrap():  alarm_ticks++ ; интервал достигнут и обработчик не работает?
               alarm_tf = *trapframe          (копия всех регистров, epc = X)
               trapframe->epc = handler
        |  userret + sret
        v
  handler() в режиме пользователя  ...  sigreturn()  -> ecall
        |
        v
  sys_sigreturn():  *trapframe = alarm_tf     (снова epc = X)
        |  userret + sret
        v
  программа продолжает работу с адреса X с теми же регистрами
  ```,
  caption: [Доставка одного сигнала таймера],
)

Принятые решения:
- Ядро сохраняет *весь* trapframe, а не часть регистров: прерывание может прийти между
  любыми двумя инструкциями, поэтому любой регистр (в том числе `t0`–`t6`, `a0`–`a7`) может
  содержать нужное значение.
- Копия хранится внутри `struct proc` (288 байт). Дополнительное выделение памяти не нужно,
  и пользовательская программа не может изменить сохранённое состояние.
- Тики считаются в `usertrap()`, то есть только тики, пришедшие во время работы процесса в
  пользовательском режиме. Запустить обработчик всё равно можно только при возврате в
  пользовательский режим.
- Флаг `alarm_inhandler` запрещает новый вызов, пока обработчик работает; иначе второй вызов
  перезаписал бы сохранённое состояние, и программа не смогла бы вернуться.
- Таймер включён, если `interval > 0`. Адрес обработчика 0 допустим (в демонстрационной
  программе обработчик расположен по адресу `0x0`).
- В дочернем процессе после `fork()` таймер выключен; после `exec()` он выключается, так как
  старого адреса обработчика в новой программе нет.

== Изменения в коде

#figure(
  table(
    columns: (auto, 1fr),
    table.header([*Файл*], [*Изменение*]),
    [`kernel/syscall.h`], [номера `SYS_sigalarm 23`, `SYS_sigreturn 24`],
    [`kernel/syscall.c`], [объявления и две записи в таблице `syscalls[]`],
    [`user/usys.pl`, `user/user.h`], [пользовательские заглушки и прототипы на C],
    [`kernel/proc.h`], [новые поля `struct proc`: `alarm_interval`, `alarm_handler`, `alarm_ticks`, `alarm_inhandler`, `alarm_tf`],
    [`kernel/proc.c`], [`allocproc()`: поля обнуляются для каждого нового процесса],
    [`kernel/exec.c`], [`kexec()`: таймер выключается],
    [`kernel/sysproc.c`], [`sys_sigalarm()`, `sys_sigreturn()`],
    [`kernel/trap.c`], [`usertrap()`: подсчёт тиков и запуск обработчика],
    [`user/alarmtest.c`], [тесты (новый файл)],
    [`user/alarmdemo.c`], [демонстрационная программа (новый файл)],
    [`Makefile`], [`_alarmtest`, `_alarmdemo` добавлены в `UPROGS`],
    [`ci/test/…`, `.github/workflows/UserTests.yml`], [набор тестов `alarmtest` для CI в ветке `lab-alarm`],
  ),
  caption: [Изменённые файлы],
)

Новые поля `struct proc` (`kernel/proc.h`):
```c
int alarm_interval;        // fire every alarm_interval ticks; 0 = off
uint64 alarm_handler;      // user address of the handler function
int alarm_ticks;           // ticks passed since the last fire
int alarm_inhandler;       // 1 while the handler runs (no re-entry)
struct trapframe alarm_tf; // user registers saved before the handler
```

Подсчёт тиков и запуск обработчика (`kernel/trap.c`, `usertrap()`, после проверки
`killed(p)` и перед `yield()`):
```c
if (which_dev == 2 && p->alarm_interval > 0) {
  p->alarm_ticks++;
  if (p->alarm_ticks >= p->alarm_interval && !p->alarm_inhandler) {
    p->alarm_ticks = 0;
    p->alarm_inhandler = 1;
    p->alarm_tf = *p->trapframe;           // save all user registers
    p->trapframe->epc = p->alarm_handler;  // return into the handler
  }
}
```
Сравнение `>=`, а не `==`: пока работает обработчик, тики продолжают считаться, и счётчик
может перейти через значение интервала.

Системные вызовы (`kernel/sysproc.c`):
```c
uint64
sys_sigalarm(void)
{
  int interval;
  uint64 handler;
  struct proc *p = myproc();

  argint(0, &interval);
  argaddr(1, &handler);
  if (interval < 0)
    return -1;
  p->alarm_interval = interval;
  p->alarm_handler = handler;
  p->alarm_ticks = 0;
  return 0;
}

uint64
sys_sigreturn(void)
{
  struct proc *p = myproc();

  if (!p->alarm_inhandler)
    return -1;
  *p->trapframe = p->alarm_tf;
  p->alarm_inhandler = 0;
  return p->trapframe->a0;
}
```
`sigreturn` — тоже системный вызов, поэтому `syscall()` записывает его результат в
`trapframe->a0`. Если бы он возвращал 0, прерванный код получил бы 0 в регистре `a0`.
Возврат сохранённого `a0` оставляет регистр без изменений. Увеличение `epc += 4`,
сделанное для этого `ecall`, затирается восстановленной копией, поэтому программа
продолжает работу с самой прерванной инструкции, которая ещё не была выполнена.

Ядро никогда не читает память по адресу обработчика, а только записывает его в `epc`.
Неверный адрес приведёт к page fault в пользовательском режиме, и будет завершён только этот
процесс.

= Тестирование

== Окружение

Docker-образ курса `vityamand/xv6` (Ubuntu 26.04 LTS, `riscv64-unknown-elf-gcc` 14.2.0,
QEMU 10.2.1) — тот же образ, что и в CI курса. Хост: MacBook Air M2.

== Тесты

В шаблонном репозитории нет теста для этого задания, поэтому я написал `user/alarmtest.c`:

#figure(
  table(
    columns: (auto, 1fr, 1fr),
    table.header([*Тест*], [*Что делает*], [*Не проходит, если*]),
    [test0], [`sigalarm(2, periodic)`, ждёт, пока обработчик не выполнится], [обработчик не вызывается],
    [test1], [цикл до 10 сигналов; `a += i`, `b += 3*i` хранятся в регистрах; проверка `a = i(i-1)/2`, `b = 3a`], [регистры не восстанавливаются; сигнал не периодический],
    [test2], [интервал 1, обработчик работает 5 тиков; счётчик активных обработчиков должен быть ≤ 1], [обработчик запускается повторно во время работы],
    [test3], [ассемблерная вставка: `a0 = 0xac`, цикл до срабатывания обработчика, затем чтение `a0`], [`sigreturn` изменяет `a0`],
    [test4], [`sigalarm(0, 0)` сразу после установки; ожидание 10 тиков], [таймер не выключается],
    [test5], [родитель устанавливает таймер и вызывает `fork()`; потомок ждёт 10 тиков], [потомок наследует таймер],
  ),
  caption: [Тесты в `alarmtest`],
)

Результат (`alarmtest` в xv6):
```
test0 start
test0 passed (1 alarms)
test1 start
test1 passed (10 alarms)
test2 start
test2 passed (2 alarms)
test3 start
test3 passed
test4 start
test4 passed
test5 start
test5 passed
alarmtest finished
```

Тесты также запускались скриптом CI `sh ./ci/test/run.sh alarmtest`: все 6 пройдены.

*Проверка, что тесты находят ошибки.* Я специально сделал две неправильные версии ядра.
Без проверки `!p->alarm_inhandler` test2 вывел `handler re-entered`. С `return 0` в
`sys_sigreturn` test3 вывел `a0 = 0x0, want 0xac`. С правильным кодом все тесты проходят.

*Регрессия.* `./test-xv6.py -q usertests`: `ALL TESTS PASSED`. Проверка форматирования
`make fmt-check` проходит.

== Демонстрация

`alarmdemo [ticks]` печатает точку каждые 10 000 000 итераций цикла; обработчик печатает
`alarm! N`. После 5 сигналов программа завершается.

```
$ alarmdemo
alarmdemo: handler every 5 ticks
................
alarm! 1
...................
alarm! 2
...
alarmdemo: done, 5 alarms
$ alarmdemo 20
alarmdemo: handler every 20 ticks
..........................................................................
alarm! 1
...
```
При интервале 20 тиков между сигналами примерно в 4 раза больше точек, чем при 5 тиках.
После каждого `alarm!` точки продолжаются — основной цикл возобновляется после `sigreturn`.

== Проверка в отладчике

`make CPUS=1 qemu-gdb`, точка останова на `sys_sigreturn`, затем `alarmdemo` в xv6:

#figure(
  table(
    columns: (auto, auto, 1fr),
    table.header([*Выражение*], [*Значение*], [*Смысл*]),
    [`myproc()->alarm_inhandler`], [1], [обработчик выполняется],
    [`myproc()->alarm_handler`], [`0x0`], [адрес `handler` (см. `user/alarmdemo.asm`)],
    [`myproc()->alarm_tf.epc`], [`0xbc`], [прерванная инструкция в цикле `main`],
    [`myproc()->trapframe->epc`], [`0x47e`], [после `ecall` в заглушке `sigreturn` (`0x47a` + 4)],
    [после `finish`: `trapframe->epc`], [`0xbc`], [процесс возвращается в `main`],
    [после `finish`: `alarm_inhandler`], [0], [следующий сигнал разрешён],
  ),
  caption: [Состояние процесса при `sigreturn`],
)

= Ограничения

- Считаются только тики в пользовательском режиме. Процесс, заблокированный в `read()`, не
  получает тиков, поэтому такой таймер не может прервать блокирующий вызов. Для этого ядру
  нужно считать реальное время для каждого процесса, будить спящий процесс и возвращать из
  системного вызова ошибку (как `EINTR` в Linux).
- Точность — один тик (около 0,1 с). Обработчик выполняется, только когда процесс получает
  процессор.
- Сигналы не ставятся в очередь: если обработчик работает дольше интервала, несколько
  периодов дают один вызов.
- Обработчик обязан вызвать `sigreturn()`. В Linux ядро записывает в `ra` адрес
  трамплина `sigreturn`, поэтому обработчик может просто вернуться.

Реализованный вызов ближе всего к `setitimer(ITIMER_VIRTUAL)` в Linux (пользовательское
процессорное время), а не к `alarm()` (реальное время).

= Вывод

Я добавил в xv6 системные вызовы `sigalarm` и `sigreturn`. Ядро считает тики таймера
процесса в `usertrap()`. Когда интервал истёк, оно сохраняет копию всех пользовательских
регистров и подменяет адрес возврата `epc` на адрес обработчика. `sigreturn` восстанавливает
регистры, и программа продолжает работу с прерванной инструкции. Флаг запрещает повторный
вызов, пока обработчик работает. Все 6 тестов `alarmtest` проходят, а `usertests` показывают,
что остальная система не сломана.

Работа показала, как управление переходит между пользовательским режимом и ядром: всё
состояние программы находится в trapframe, поэтому ядро может изменить, где и как программа
продолжит работу. Так устроены сигналы в UNIX-системах: аппаратное прерывание передаёт
управление ядру, а программное событие доставляется процессу при возврате в
пользовательский режим.

#pagebreak()

= Приложение А. Воспроизведение

```
git clone -b lab-alarm https://github.com/simu18/os-course.git && cd os-course/lab/xv6-alarm/xv6-riscv
make clean && make qemu
# inside xv6:
alarmtest
alarmdemo
alarmdemo 20
# exit QEMU: Ctrl-A, then X

# automatic tests:
sh ./ci/test/run.sh alarmtest
./test-xv6.py -q usertests
```
