#include "bldc_drv.h"

enum { F_CONFIG=1u, F_COMMAND=2u, F_SNAP=4u, F_STOP=8u, POLLS=4096u };

static int transact(uint32_t bit, uint32_t addr, uint32_t value)
{
    uint32_t status = BLDC_REG(B_STATUS);
    if (!(status & 1u) || (status & (bit << 1))) return -1;
    // Done and reject are sticky. A previous successful operation cannot
    // satisfy this one. An accepted STOP need not wait for an idle cfg.
    BLDC_REG(B_FLAGS) = bit | (bit << 4);
    BLDC_REG(addr) = value;
    for (unsigned i=0; i<POLLS; ++i) {
        uint32_t f = BLDC_REG(B_FLAGS);
        if (f & (bit << 4)) return -2;
        if (f & bit) return 0;
    }
    return -3;
}

int bldc_commit(const bldc_config *c)
{
    if (!c || c->align>2 || c->sync_rect>1 || c->dead_ticks>4095 ||
        c->u>c->arr+1u || c->v>c->arr+1u || c->w>c->arr+1u) return -4;
    BLDC_REG(B_TIMING) = ((uint32_t)c->arr<<16) | c->psc;
    BLDC_REG(B_U)=c->u;
    BLDC_REG(B_V)=c->v;
    BLDC_REG(B_W)=c->w;
    BLDC_REG(B_MODE)=c->dead_ticks | ((uint32_t)c->align<<16) | ((uint32_t)c->sync_rect<<18);
    BLDC_REG(B_HALL)=c->filter_ticks | ((uint32_t)c->hall_mask<<16);
    int rc = transact(F_CONFIG,B_COMMIT,1);
    if (rc) return rc;
    uint32_t seq = BLDC_REG(B_SEQ);
    if ((seq>>16) != (seq&0xffffu)) return -5;
    rc = (int)(BLDC_REG(B_RESULT)&15u);
    if (!rc && (!(BLDC_REG(B_STATUS)&64u) || BLDC_REG(B_APPLIED)!=(seq&0xffffu))) return -5;
    return rc;
}

int bldc_command(enum bldc_opcode op, uint32_t arg)
{
    if ((unsigned)op>B_SW_FAULT) return -4;
    BLDC_REG(B_ARG)=arg;
    int rc = transact(F_COMMAND,B_CMD,(uint32_t)op);
    return rc ? rc : (int)((BLDC_REG(B_RESULT)>>4)&15u);
}

int bldc_snapshot_read(bldc_snapshot *s)
{
    if (!s) return -4;
    int rc = transact(F_SNAP,B_SNAP,1);
    if (rc) return rc;
    if (!(BLDC_REG(B_STATUS)&32u)) return -5;
    s->state=BLDC_REG(B_SNAP0);
    s->pending=BLDC_REG(B_SNAP1);
    s->ticks=BLDC_REG(B_TICKS);
    s->speed=BLDC_REG(B_SPEED);
    return 0;
}

int bldc_stop(void) { return transact(F_STOP,B_STOP,1); }

int bldc_set_phase(const bldc_snapshot *s, uint8_t phase)
{
    if (!s || (s->state & 0x180000u)!=0x180000u || phase>63) return -4;
    uint32_t arg=((s->state&0xffffu)<<9) | (((s->state>>16)&7u)<<6) | phase;
    return bldc_command(B_SET_PHASE,arg);
}

int bldc_rpm(const bldc_snapshot *s, uint32_t pairs, uint32_t *rpm)
{
    // Only for verified adjacent Hall transitions, six per electrical turn.
    // 60 * 100 MHz / 6 = 1e9. Split divisions avoid overflowing ticks*pairs.
    if (!s || !rpm || !pairs || !s->ticks || (s->speed&3u)!=1u) return -4;
    *rpm = 1000000000u / s->ticks / pairs;
    return 0;
}
