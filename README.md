# Awake

A small macOS menu-bar app that keeps the Mac awake, optionally with the lid closed.

The design and behavior follow [KeepingYouAwake](https://github.com/newmarcel/KeepingYouAwake) by Marcel Dierkes
(MIT). Awake is a Swift rewrite that builds with the Command Line Tools alone.

## Install

Needs macOS 13 or later and the Command Line Tools (no Xcode).

```sh
make install   # builds, signs ad hoc and copies to /Applications/Awake.app
make test
```

Quit and reopen a running Awake to pick up a new build. It does not update itself.

## Use

- Left-click the cup: start or stop, for the default duration.
- Right-click or Ctrl-click: the menu, with other durations, the default duration and the settings below.
- A full cup means Awake is active.

| Setting | Effect |
| --- | --- |
| Allow display sleep | The display may sleep, the system does not. |
| Keep awake with lid closed | See below. |
| Battery threshold | On battery at or below this charge, Awake stops and refuses to start. |
| Start at login | Registers Awake as a login item. |

## Lid-closed mode

Idle-sleep prevention (`caffeinate`) does not stop a Mac from sleeping when the lid closes. With "keep awake with lid
closed" on, an activation also runs `pmset -a disablesleep 1`, and sets it back to `0` when the activation ends.

> **Warning:** a closed MacBook that stays awake, for example in a bag, can get very hot and drain its battery. Set a
> battery threshold, and stop Awake before you pack the Mac.

`pmset` needs root. Awake calls it with `sudo -n`, which works only with this rule in `/etc/sudoers.d/awake-pmset`
(replace `<user>` with your user name). It allows these two commands and nothing else:

```
<user> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
```

Edit it with `sudo visudo -f /etc/sudoers.d/awake-pmset`, which refuses a broken rule. Without the rule Awake shows an
error and keeps the Mac awake only while the lid is open.

Awake restores system sleep when an activation ends, when you quit it and on every launch. If it is killed with
`kill -9` or the Mac panics, sleep stays disabled until the next launch. To check and fix it by hand:

```sh
pmset -g | grep SleepDisabled    # no output or 0 is normal
sudo pmset -a disablesleep 0
```
