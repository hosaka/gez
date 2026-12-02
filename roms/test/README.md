# Test ROMs

The DMG test ROMs from [c-sp/game-boy-test-roms](https://github.com/c-sp/game-boy-test-roms) (v7.0), written by:

- [AGE test roms](https://github.com/c-sp/age-test-roms) by [c-sp](https://github.com/c-sp)
- [Blargg's test roms](https://github.com/retrio/gb-test-roms) by [Shay Green (Blargg)](http://www.slack.net/~ant/)
- [Bully](https://github.com/Hacktix/BullyGB), [Scribbltests](https://github.com/Hacktix/scribbltests) and [Strikethrough](https://github.com/Hacktix/strikethrough.gb) by [Hacktix](https://github.com/Hacktix)
- [dmg-acid2](https://github.com/mattcurrie/dmg-acid2) and [Mealybug Tearoom Tests](https://github.com/mattcurrie/mealybug-tearoom-tests) by [Matt Currie](https://github.com/mattcurrie)
- [GBMicrotest](https://github.com/aappleby/GBMicrotest) by [aappleby](https://github.com/aappleby)
- [little-things-gb](https://github.com/pinobatch/little-things-gb) (firstwhite) by [Damian Yerrick](https://github.com/pinobatch)
- [MBC3 Tester](https://github.com/EricKirschenmann/MBC3-Tester-gb) by [Eric Kirschenmann](https://github.com/EricKirschenmann)
- [Mooneye Test Suite](https://github.com/Gekkio/mooneye-test-suite) by [Joonas Javanainen](https://github.com/Gekkio), MIT licensed, Copyright (C) 2014-2022 Joonas Javanainen
- [TurtleTests](https://github.com/Powerlated/TurtleTests) by [Brian Jia](https://github.com/Powerlated)

And from elsewhere:

- [windesync-validate](https://github.com/LIJI32/SameBoy/issues/278#issuecomment-1192067421) by [nitro2k01](https://github.com/nitro2k01), from SameBoy issue #278, with its reference screen captured from an SGB, which a DMG matches

And gez's own, in [gez-test-roms](gez-test-roms), for what the others don't cover. They pass like Mooneye's, and when they fail B, C and L are 0x42, D is the check that failed (numbered from 1, in the order they run), E what it read and H what it expected:

- `mbc3/rom_bank`: 7-bit ROM bank, 0 is 1 but 0x20, 0x40 and 0x60 aren't
- `mbc3/ram`: 4 RAM banks, switched on with 0x0A, the clock's registers kept apart from RAM
- `mbc3/rtc_bits`: each clock register only keeps the bits it uses, the rest read as 0
- `mbc3/rtc_tick`: a tick a second (within 5 ms), latching, halting, writing the seconds starts the second over
- `mbc3/rtc_rollover`: carrying into minutes, hours and the 9-bit day count, and the sticky day carry
- `mbc3/rtc_invalid`: out-of-range values count on to the top of their bits and wrap without carrying, from [rtc3test](https://github.com/aaaaaa123456789/rtc3test)
- `mbc5/ram`: 16 RAM banks, and only exactly 0x0A switches them on
- `no_mbc/ram`: RAM with no mapper is always on, and there's nothing to switch banks
