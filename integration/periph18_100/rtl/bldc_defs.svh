// Fixed-10-kHz motor interface. Include inside a module (local constants).
// Packed MSB -> LSB: mask, sync_rect, filter_ticks[15:0], align, dead, W, V, U, K.
localparam integer SNAP_W = 82;
localparam integer CFG_10K_W = 91 + DT_W;
localparam [2:0] CMD_START       = 3'd0,
                 CMD_SET_PHASE   = 3'd1,
                 CMD_CLEAR_IRQ   = 3'd2,
                 CMD_CLEAR_FAULT = 3'd3,
                 CMD_SET_IRQ_MASK= 3'd4,
                 CMD_SW_FAULT    = 3'd5;
localparam [3:0] RES_OK          = 4'd0,
                 RES_INVALID     = 4'd1,
                 RES_BUSY        = 4'd2,
                 RES_BAD_STATE   = 4'd3,
                 RES_ABORTED     = 4'd4,
                 RES_NOT_READY   = 4'd5,
                 RES_FAULT_ACTIVE= 4'd6,
                 RES_LIMIT       = 4'd7,
                 RES_STALE_PHASE = 4'd8;
