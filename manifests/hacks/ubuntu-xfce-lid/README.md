# Bloqueo al cerrar la tapa en Ubuntu Xfce

```sh
anx hacks plan ubuntu-xfce-lid
anx hacks apply ubuntu-xfce-lid
```

Aplica el perfil desde tu sesión Xfce con la tapa abierta. Al cerrarla se bloquea la sesión tanto con batería como con corriente. Con permisos de administrador, el perfil aplica la política a `systemd-logind` también si hay una base o un monitor externo. En modo `--no-sudo`, Xfce maneja la tapa cuando el equipo usa su pantalla interna y omite esa acción en algunas configuraciones con pantalla externa. [Documentación de logind](https://www.freedesktop.org/software/systemd/man/latest/logind.conf.html#HandleLidSwitch=)

La suspensión manual sigue disponible desde el menú de Xfce o con `anx sleep suspend`. Comprueba el bloqueo cerrando y abriendo la tapa. El registro del kernel no debería mostrar una nueva entrada de suspensión para ese cierre.

```sh
systemd-inhibit --list
journalctl -k -b -g 'PM: suspend entry'
```

Para restaurar la política anterior, usa la copia de ANX. Si el perfil creó `/etc/systemd/logind.conf.d/70-anx-lid-lock.conf`, retira ese archivo y recarga `systemd-logind`.
