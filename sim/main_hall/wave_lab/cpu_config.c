// 独立仿真固件。只改影子寄存器并提交配置，不写 CMD，不启动电机。
#include "bldc_drv.h"

static const bldc_config a = {
    .psc=1, .arr=999, .u=100, .v=300, .w=500,
    .dead_ticks=8, .filter_ticks=4, .hall_mask=0x7e
};
static const bldc_config b = {
    .psc=3, .arr=1999, .u=400, .v=800, .w=1200,
    .dead_ticks=12, .filter_ticks=6, .hall_mask=0x7e
};

static void fail(unsigned code)
{
    BLDC_REG(B_ARG) = 0xdead0000u | code;
    for (;;) __asm__ volatile("nop");
}

void handle_m_ext_interrupt(void) { fail(0xff); }

// 这两个配置均使用左对齐，关闭同步整流。
static int shadow_matches(const bldc_config *c)
{
    return BLDC_REG(B_TIMING)==(((uint32_t)c->arr<<16) | c->psc) &&
           BLDC_REG(B_U)==c->u && BLDC_REG(B_V)==c->v && BLDC_REG(B_W)==c->w &&
           BLDC_REG(B_MODE)==c->dead_ticks &&
           BLDC_REG(B_HALL)==(((uint32_t)c->hall_mask<<16) | c->filter_ticks);
}

// 单独写 COMMIT，避免重写影子值。第三次也借此绕过驱动的参数预检，
// 让硬件实际收到非法的 U 比较值。先清上一笔的完成和拒收标志。
static void submit_shadow(void)
{
    BLDC_REG(B_FLAGS) = 0x11;
    BLDC_REG(B_COMMIT) = 1;
    for (unsigned i=0; i<256; ++i) {
        uint32_t flags = BLDC_REG(B_FLAGS);
        if (flags & 0x10) fail(0x10);
        if (flags & 1) return;
    }
    fail(0x11);
}

// STATUS=0x41 表示链路已就绪、存在成功提交的配置，且各通道空闲。
// 每个检查点只向 ARG 写一个 CFG1..CFG4 标记，供仿真端观察。
static void checkpoint(unsigned step, unsigned seq, unsigned applied, unsigned result)
{
    if (BLDC_REG(B_SEQ)!=((seq<<16)|seq) || BLDC_REG(B_APPLIED)!=applied ||
        BLDC_REG(B_RESULT)!=result || BLDC_REG(B_STATUS)!=0x41) fail(0x20+step);
    BLDC_REG(B_ARG) = 0x43464730u+step;
}

int main(void)
{
    if (BLDC_REG(B_ID)!=0x424c4401u || BLDC_REG(B_STATUS)!=1) fail(1);
    if (bldc_commit(&a) || !shadow_matches(&a)) fail(2);
    checkpoint(1,1,1,0);

    BLDC_REG(B_TIMING) = ((uint32_t)b.arr<<16) | b.psc;
    BLDC_REG(B_U) = b.u;
    BLDC_REG(B_V) = b.v;
    BLDC_REG(B_W) = b.w;
    BLDC_REG(B_MODE) = b.dead_ticks;
    BLDC_REG(B_HALL) = ((uint32_t)b.hall_mask<<16) | b.filter_ticks;
    if (!shadow_matches(&b)) fail(3);
    checkpoint(2,1,1,0);

    submit_shadow();
    checkpoint(3,2,2,0);

    BLDC_REG(B_U) = b.arr+2u;  // 2001 超出允许上限 ARR+1=2000
    if (BLDC_REG(B_U)!=2001) fail(4);
    submit_shadow();
    checkpoint(4,3,2,1);
    return 0;
}
