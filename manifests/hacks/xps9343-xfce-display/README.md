# Pantalla del Dell XPS 13 9343 en Ubuntu Xfce

Este ajuste opcional evita las transiciones automáticas de espera y apagado
del monitor en X11 mientras el equipo recibe corriente. Puede aumentar el
consumo porque la retroiluminación puede seguir activa detrás del salvapantallas.
Se conservan el bloqueo, la política de tapa, los temporizadores de batería
y la suspensión manual. Una sesión SSH no genera actividad del teclado local.

Desde la sesión gráfica del usuario, guarda los valores actuales y revisa el plan.

```sh
xfconf-query -c xfce4-power-manager -lv | grep dpms
anx hacks plan xps9343-xfce-display
anx hacks apply xps9343-xfce-display --no-sudo
xset q
```

Con corriente, la sección DPMS debe mostrar cero en Standby, Suspend y Off.
Para verificar la recuperación, bloquea la sesión y espera más que el antiguo
tiempo de apagado. Comprueba que el teclado muestra la solicitud de contraseña.
Si vuelve a ocurrir, desde SSH revisa el diario del arranque actual y el estado
del monitor antes de reiniciar. Con la sesión X11 autorizada puedes solicitar
el encendido sin desbloquear la sesión.

```sh
journalctl -b -k -g 'PM: suspend|PM: hibernation|GPU HANG|i915|drm'
xset q
xset dpms force on
```

Para volver a los tiempos anteriores, usa los minutos que registraste al inicio.
Este ejemplo restaura 20 y 30 minutos.

```sh
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-on-ac-off -s 30
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-on-ac-sleep -s 20
```
