"""Repair a PLIC claim in an integration copy. This module performs no I/O."""


def fix_plic(text: str) -> str:
    """Compare the ID actually sampled by the response stage at command acceptance."""
    before = (
        "icb_claim_irq   [i] = icb_claim_irq[i] | "
        "((icb_rsp_rdata == i) & icb_cmd_sel_clam & icb_cmd_rd_hsked);"
    )
    after = before.replace("icb_rsp_rdata", "rsp_rdata")
    if text.count(after) == 1 and before not in text:
        return text
    if text.count(before) != 1 or after in text:
        raise ValueError("Unexpected sirv_plic_man.v claim logic; review before patching")
    return text.replace(before, after, 1)
