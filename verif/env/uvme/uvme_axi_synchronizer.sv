// Copyright 2026 Thales France
//
// Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
// You may obtain a copy of the License at https://solderpad.org/licenses/


`ifndef __UVME_AXI_SYNCHRONIZER_SV__
`define __UVME_AXI_SYNCHRONIZER_SV__


/**
 * AXI slave synchronizer of the CVA6 environment: the AXI agent memory, plus
 * a read error region a test can declare.
 *
 * A test that defines the ELF symbols axi_rd_err_start and axi_rd_err_end
 * (absolute addresses, end excluded) gets a SLVERR response, with zero data,
 * for every read beat in [axi_rd_err_start, axi_rd_err_end). Without these
 * symbols it behaves as uvma_axi_amo_synchronizer_c.
 */
class uvme_axi_synchronizer_c extends uvma_axi_amo_synchronizer_c;

   bit               rd_err_valid;
   longint unsigned  rd_err_start;
   longint unsigned  rd_err_end;

   `uvm_component_utils(uvme_axi_synchronizer_c)

   extern function new(string name = "uvme_axi_synchronizer_c", uvm_component parent);

   /**
    * Reads the error region from the ELF symbols of the test.
    */
   extern function void build_phase(uvm_phase phase);

   /**
    * Reads the data of the next beat, then turns its response into SLVERR
    * when it falls in the error region.
    */
   extern task read_data(int selected_id);

endclass : uvme_axi_synchronizer_c


function uvme_axi_synchronizer_c::new(string name = "uvme_axi_synchronizer_c", uvm_component parent);

   super.new(name, parent);

endfunction : new


function void uvme_axi_synchronizer_c::build_phase(uvm_phase phase);

   string binary;

   super.build_phase(phase);

   rd_err_valid = 0;
   if ($value$plusargs("elf_file=%s", binary) && binary != "") begin
      read_elf(binary);
      if (read_symbol("axi_rd_err_start", rd_err_start) == 0 &&
          read_symbol("axi_rd_err_end", rd_err_end) == 0 &&
          rd_err_end > rd_err_start) begin
         rd_err_valid = 1;
         `uvm_info("UVMEAXISYNC", $sformatf("Read error response in [0x%0h, 0x%0h)",
                                            rd_err_start, rd_err_end), UVM_NONE)
      end
   end

endfunction : build_phase


task uvme_axi_synchronizer_c::read_data(int selected_id);

   int               beat = -1;
   longint unsigned  addr;

   if (rd_err_valid && r_trs_queue.exists(selected_id)) begin
      foreach (r_trs_queue[selected_id][i]) begin
         if (r_trs_queue[selected_id][i].m_trs_status == ADDR_DATA_NOT_COMPLETE) begin
            beat = i;
            break;
         end
      end
   end

   super.read_data(selected_id);

   if (beat >= 0 && r_trs_queue[selected_id][beat].m_trs_status == WAITING_RESP) begin
      addr = r_trs_queue[selected_id][beat].m_addr + r_trs_queue[selected_id][beat].lower_byte_lane;
      if (addr >= rd_err_start && addr < rd_err_end) begin
         r_trs_queue[selected_id][beat].m_data[0] = '0;
         r_trs_queue[selected_id][beat].m_resp[0] = uvma_axi_pkg::SLVERR;
         `uvm_info("UVMEAXISYNC", $sformatf("SLVERR on the read of 0x%0h", addr), UVM_LOW)
      end
   end

endtask : read_data


`endif // __UVME_AXI_SYNCHRONIZER_SV__
