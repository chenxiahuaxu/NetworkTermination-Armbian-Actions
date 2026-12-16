if printenv bootfromsd; then exit; fi;
setenv active_slot normal; setenv avb2 0; setenv upgrade_step 2;
setenv bootsplash 'splash plymouth.ignore-serial-consoles';
if fatload mmc 1:a 0x2000000 Image; then mw.l 0x2000008 0x02000000; if fatload mmc 1:a 0x8000000 dtb.img; then setenv fdtaddr 0x8000000; setenv bootargs console=ttyAML0,115200n8 console=tty0 ${bootsplash} rootwait rw root=/dev/mmcblk1p12; booti 0x2000000 - 0x8000000; fi; fi;
