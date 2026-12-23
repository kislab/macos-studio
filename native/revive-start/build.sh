#!/bin/bash
# Builds osstudio.img (first program + animation) for the rescue stick. Needs: brew install llvm lld
set -e; cd "$(dirname "$0")"
/opt/homebrew/opt/llvm/bin/clang --target=x86_64-linux-gnu -O3 -ffast-math -fno-math-errno -ffreestanding -fno-stack-protector -fno-builtin -nostdlib -static -fno-pic -mno-red-zone -Wall -Wno-unused-function -c splash.c -o splash.o
/opt/homebrew/bin/ld.lld -static -s --build-id=none -o osstudio-revive splash.o
chmod 755 osstudio-revive
python3 - <<'P'
d=open('osstudio-revive','rb').read(); out=b''
def add(name,mode,data=b'',ino=0):
    global out
    n=name.encode()+b'\0'; h=b'070701'+b''.join(b'%08x'%v for v in (ino,mode,0,0,1,0,len(data),0,0,0,0,len(n),0))+n
    h+=b'\0'*(-len(h)%4); out+=h+data+b'\0'*(-len(data)%4)
add('osstudio-revive',0o100755,d,900001); add('TRAILER!!!',0)
open('osstudio.img','wb').write(out+b'\0'*(-len(out)%512))
P
ls -la osstudio-revive osstudio.img
