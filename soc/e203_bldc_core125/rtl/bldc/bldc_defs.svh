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

// Private mailbox code. Bus writes of opcodes >= 6 still fail at the ICB port.
localparam [2:0] CMD_INVALID = 3'd7;

// Software chooses the sector. Only permit a permutation of PWM, sink,
// off. No solid high side, all-PWM or embedded Hall-to-sector table.
function automatic legal_phase(input [5:0] action);
    reg [1:0] u,v,w;
    begin
        {w,v,u} = action;
        legal_phase = u != 2 && v != 2 && w != 2 && u != v && v != w && u != w;
    end
endfunction

// Side-effect free: only immutable command fields participate. Invalid
// formats must still cross the link and complete (STOP takes priority).
function automatic [2:0] checked_opcode(input [2:0] op, input [31:0] arg);
    reg ok;
    begin
        case (op)
            CMD_START, CMD_SW_FAULT:         ok = arg == 0;
            CMD_SET_PHASE:                   ok = arg[31:25] == 0 && legal_phase(arg[5:0]);
            CMD_CLEAR_IRQ, CMD_SET_IRQ_MASK: ok = arg[31:16] == 0;
            CMD_CLEAR_FAULT:                 ok = arg[31:4] == 0;
            default:                         ok = 1'b0;
        endcase
        checked_opcode = ok ? op : CMD_INVALID;
    end
endfunction
