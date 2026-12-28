/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: UHID ABI layout check (C side).
 *
 * Verifies sizeof/offsetof of the official UAPI structs that the Rust broker
 * (uhid.rs) parses.  The Rust side asserts the same offsets
 * (abi_offsets_match_uapi): rd_data at 276, INPUT2 size at 0, START dev_flags
 * 8 bytes.  The total struct uhid_event size is header-version dependent and
 * is NOT parsed by the broker (it reads type + payload), so it is only shown.
 */
#define _GNU_SOURCE
#include <linux/uhid.h>
#include <stddef.h>
#include <stdio.h>

int main(void) {
    printf("sizeof(struct uhid_event)=%zu\n", sizeof(struct uhid_event));
    printf("offsetof(uhid_event,u)=%zu\n", offsetof(struct uhid_event, u));
    printf("sizeof(struct uhid_create2_req)=%zu\n", sizeof(struct uhid_create2_req));
    printf("offsetof(create2_req,rd_data)=%zu\n",
           offsetof(struct uhid_create2_req, rd_data));
    printf("offsetof(create2_req,rd_size)=%zu\n",
           offsetof(struct uhid_create2_req, rd_size));
    printf("sizeof(struct uhid_input2_req)=%zu\n", sizeof(struct uhid_input2_req));
    printf("offsetof(input2_req,size)=%zu\n",
           offsetof(struct uhid_input2_req, size));
    printf("sizeof(start dev_flags)=%zu\n",
           sizeof(((struct uhid_event *)0)->u.start.dev_flags));
    printf("offsetof(output_req,data)=%zu\n",
           offsetof(struct uhid_event, u.output.data));
    printf("offsetof(output_req,size)=%zu\n",
           offsetof(struct uhid_event, u.output.size));
    printf("offsetof(output_req,rtype)=%zu\n",
           offsetof(struct uhid_event, u.output.rtype));

    /* rd_data at offset 276 within create2_req (== payload offset in uhid.rs). */
    if (offsetof(struct uhid_create2_req, rd_data) != 276) {
        fprintf(stderr, "rd_data offset mismatch\n");
        return 1;
    }
    /* Formal uhid_output_req layout: data@4, size@4100, rtype@4102. */
    if (offsetof(struct uhid_event, u.output.data) != 4 ||
        offsetof(struct uhid_event, u.output.size) != 4100 ||
        offsetof(struct uhid_event, u.output.rtype) != 4102) {
        fprintf(stderr, "uhid_output_req offset mismatch\n");
        return 1;
    }
    /* INPUT2 size is the first field (offset 0), matching uhid.rs. */
    if (offsetof(struct uhid_input2_req, size) != 0) {
        fprintf(stderr, "input2_req size offset mismatch\n");
        return 1;
    }
    /* START/STOP event is 4 (type) + 8 (dev_flags) = 12 bytes. */
    if (sizeof(((struct uhid_event *)0)->u.start.dev_flags) != 8) {
        fprintf(stderr, "start dev_flags size mismatch\n");
        return 1;
    }
    printf("abi ok\n");
    return 0;
}