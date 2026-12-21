// Lint-only stand-ins for Altera IP the top level instantiates
module pll(input refclk, input rst, output outclk_0, output outclk_1, output outclk_2, output outclk_3, input [63:0] reconfig_to_pll, output [63:0] reconfig_from_pll, output locked);
endmodule
module pll_cfg(input mgmt_clk, input mgmt_reset, output mgmt_waitrequest, input mgmt_read, output [31:0] mgmt_readdata,
               input mgmt_write, input [5:0] mgmt_address, input [31:0] mgmt_writedata, output [63:0] reconfig_to_pll, input [63:0] reconfig_from_pll);
endmodule
module sync_fix(input clk, input sync_in, output sync_out); assign sync_out = sync_in; endmodule
module altddio_out #(parameter extend_oe_disable="OFF", intended_device_family="", invert_output="OFF", lpm_hint="", lpm_type="",
                     oe_reg="", power_up_high="OFF", parameter int width=1)
  (input [width-1:0] datain_h, input [width-1:0] datain_l, input outclock, output [width-1:0] dataout,
   input outclocken, input aclr, input aset, input sclr, input sset, input oe, input oe_out);
endmodule
