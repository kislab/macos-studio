#!/bin/bash
# The whole graphical session: a window manager without desktop or panel, and the rescue program.
cd /root/osstudio
exec >> /var/log/osstudio-rettung.log 2>&1
touch /dev/osstudio-bereit                                   # last step of the loading screen
if [ -x osstudio-revive ]; then ./osstudio-revive & sleep 0.3; pkill -x -o osstudio-revive; fi
xsetroot -cursor_name left_ptr
xset s off -dpms
xfwm4 --compositor=off --sm-client-disable &
# A crash must not leave the technician with an empty screen; only after several the normal desktop appears.
for attempt in 1 2 3 4 5; do python3 rettung.py && break; sleep 1; done
pkill -x osstudio-revive
exec startxfce4
