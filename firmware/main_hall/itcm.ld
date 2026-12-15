OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY {
    ITCM (rx) : ORIGIN = 0x80000000, LENGTH = 16K
    DTCM (rw) : ORIGIN = 0x90000000, LENGTH = 16K
}
SECTIONS {
    .text : {
        KEEP(*(.init))
        *(.text.trap)
        *(.text .text.*)
        . = ALIGN(4);
    } > ITCM
    .data : {
        . = ALIGN(4);
        __data_start = .;
        *(.rodata .rodata.* .srodata .srodata.*)
        *(.data .data.* .sdata .sdata.*)
        . = ALIGN(4);
        __data_end = .;
    } > DTCM AT> ITCM
    __data_load = LOADADDR(.data);
    __global_pointer$ = ORIGIN(DTCM) + 0x800;
    .bss (NOLOAD) : {
        . = ALIGN(4);
        __bss_start = .;
        *(.sbss .sbss.* .bss .bss.*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > DTCM
    __stack_top = ORIGIN(DTCM) + LENGTH(DTCM);
    __stack_limit = __stack_top - 2048;
    ASSERT(_start == ORIGIN(ITCM), "Reset address must match ITCM base")
    ASSERT(__bss_end <= __stack_limit, "Less than 2 KiB left for stack")
    ASSERT((__data_load & 3) == 0, "Unaligned data image")
    /DISCARD/ : { *(.eh_frame .eh_frame.* .comment) }
}
