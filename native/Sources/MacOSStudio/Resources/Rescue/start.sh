#!/bin/bash
# Started by SystemRescue's desktop (gui_autostart). Copies the program to memory, so it keeps running if the stick is slow.
mkdir -p /root/osstudio && cp -r /run/archiso/bootmnt/osstudio/. /root/osstudio/ && chmod 700 /root/osstudio && cd /root/osstudio
# A crash must not leave the technician with an empty desktop.
for attempt in 1 2 3; do python3 rettung.py >> /var/log/osstudio-rettung.log 2>&1 && break; sleep 2; done
