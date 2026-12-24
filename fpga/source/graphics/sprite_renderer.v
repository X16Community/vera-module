//`default_nettype none

module sprite_renderer(
    input  wire        rst,
    input  wire        clk,

    // Register interface
    output wire  [3:0] collisions,
    output reg         sprcol_irq,

    // Composer interface
    input  wire  [8:0] line_idx,
    input  wire        line_render_start,
    input  wire        frame_done,

    // Bus master interface
    output wire [14:0] bus_addr,
    input  wire [31:0] bus_rddata,
    output wire        bus_strobe,
    input  wire        bus_ack,

    // Sprite attribute RAM interface
    output wire  [7:0] sprite_idx,
    input  wire [31:0] sprite_attr,

    // Line buffer interface
    output wire  [9:0] linebuf_rdidx,
    input  wire [15:0] linebuf_rddata,

    output wire  [9:0] linebuf_wridx,
    output wire [15:0] linebuf_wrdata,
    output wire        linebuf_wren);

    reg [3:0] cur_collision_mask_r,   cur_collision_mask_next;
    reg [3:0] frame_collision_mask_r, frame_collision_mask_next;

    assign collisions = frame_collision_mask_r;

    //////////////////////////////////////////////////////////////////////////
    // Render time limitation
    //////////////////////////////////////////////////////////////////////////
    reg  [9:0] render_time_r;
    wire       render_time_done = (render_time_r == 'd798);

    // Limit render time so that VGA and composite mode get the same amount of render time
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            render_time_r <= 0;
        end else begin
            if (line_render_start) begin
                render_time_r <= 0;
            end else begin
                if (!render_time_done) begin
                    render_time_r <= render_time_r + 10'd1;
                end
            end
        end
    end

    //////////////////////////////////////////////////////////////////////////
    // Sprite searching
    //////////////////////////////////////////////////////////////////////////
    wire       fetch_busy;

    reg  [7:0] sprite_idx_r, sprite_idx_next;
    reg        sprite_attr_sel_next;

    assign sprite_idx = {sprite_idx_next[6:0], sprite_attr_sel_next};

    // Decode fields from sprite attributes

    // sprite_attr_sel_r=0
    wire [11:0] sprite_attr_addr           = sprite_attr[11:0];
    wire        sprite_attr_mode           = sprite_attr[15];
    wire  [9:0] sprite_attr_x              = sprite_attr[25:16];

    // sprite_attr_sel_r=1
    wire  [9:0] sprite_attr_y              = sprite_attr[9:0];
    wire        sprite_attr_hflip          = sprite_attr[16];
    wire        sprite_attr_vflip          = sprite_attr[17];
    wire  [1:0] sprite_attr_z              = sprite_attr[19:18];
    wire  [3:0] sprite_attr_collision_mask = sprite_attr[23:20];
    wire  [3:0] sprite_attr_palette_offset = sprite_attr[27:24];
    wire  [1:0] sprite_attr_width          = sprite_attr[29:28];
    wire  [1:0] sprite_attr_height         = sprite_attr[31:30];

    // Registers to hold attributes of sprite being rendered
    reg         sprite_mode_r;
    reg   [9:0] sprite_x_r;

    reg   [5:0] sprite_line_r;
    reg         sprite_hflip_r;
    reg   [1:0] sprite_z_r;
    reg   [3:0] sprite_collision_mask_r;
    reg   [3:0] sprite_palette_offset_r;
    reg   [1:0] sprite_width_r;
    // reg   [1:0] sprite_height_r;

    // Decode sprite height
    reg [5:0] sprite_height_pixels;
    always @* case (sprite_attr_height)
        2'd0: sprite_height_pixels = 6'd7;
        2'd1: sprite_height_pixels = 6'd15;
        2'd2: sprite_height_pixels = 6'd31;
        2'd3: sprite_height_pixels = 6'd63;
    endcase

    // Determine if sprite is on current line
    wire [9:0] ydiff          = {1'b0, line_idx} - sprite_attr_y;
    wire       sprite_on_line = ydiff <= {3'b0, sprite_height_pixels};
    wire       sprite_enabled = sprite_attr_z != 2'd0;
    wire [5:0] sprite_line    = sprite_attr_vflip ? (sprite_height_pixels - ydiff[5:0]) : ydiff[5:0];

    // Sprite find state machine states
    parameter
        SF_FIND_SPRITE  = 2'b00,
        SF_START_RENDER = 2'b01,
        SF_DONE         = 2'b11;

    // Registers used by state machine
    reg  [1:0] sf_state_r, sf_state_next;
    reg        save_hi, save_lo;
    reg        start_fetch;


    wire [7:0] sprite_idx_incr = sprite_idx_r + 8'd1;

    // Render state machine
    always @* begin
        sprite_idx_next      = sprite_idx_r;
        sf_state_next        = sf_state_r;
        sprite_attr_sel_next = 1;
        save_hi              = 0;
        save_lo              = 0;
        start_fetch          = 0;

        case (sf_state_next)
            // Find a sprite to be rendered
            SF_FIND_SPRITE: begin
                if (sprite_idx_r[7]) begin
                    sf_state_next = SF_DONE;

                end else begin
                    if (sprite_enabled && sprite_on_line) begin
                        if (!fetch_busy) begin
                            sprite_attr_sel_next = 0;
                            save_hi              = 1;
                            sf_state_next        = SF_START_RENDER;
                        end

                    end else begin
                        sprite_idx_next = sprite_idx_incr;
                    end
                end
            end

            // Start fetching it. The low half of its attributes is on sprite_attr now, so the first word's address comes
            // straight from there
            SF_START_RENDER: begin
                save_lo           = 1;
                sf_state_next     = SF_FIND_SPRITE;
                start_fetch       = 1;
                sprite_idx_next   = sprite_idx_incr;
            end

            // Wait for the next line
            SF_DONE: begin
            end
        endcase

        if (line_render_start) begin
            sf_state_next     = SF_FIND_SPRITE;
            sprite_idx_next   = 0;
            start_fetch       = 0;
        end else begin
            if (render_time_done) begin
                sf_state_next = SF_DONE;
                start_fetch   = 0;
            end
        end
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            sprite_idx_r            <= 0;
            sf_state_r              <= SF_FIND_SPRITE;

            sprite_mode_r           <= 0;
            sprite_x_r              <= 0;
            sprite_line_r           <= 0;
            sprite_hflip_r          <= 0;
            sprite_z_r              <= 0;
            sprite_collision_mask_r <= 0;
            sprite_palette_offset_r <= 0;
            sprite_width_r          <= 0;
            // sprite_height_r         <= 0;

        end else begin
            sprite_idx_r   <= sprite_idx_next;
            sf_state_r     <= sf_state_next;

            if (save_lo) begin
                sprite_mode_r           <= sprite_attr_mode;
                sprite_x_r              <= sprite_attr_x;
            end
            if (save_hi) begin
                sprite_line_r           <= sprite_line;
                sprite_hflip_r          <= sprite_attr_hflip;
                sprite_z_r              <= sprite_attr_z;
                sprite_collision_mask_r <= sprite_attr_collision_mask;
                sprite_palette_offset_r <= sprite_attr_palette_offset;
                sprite_width_r          <= sprite_attr_width;
                // sprite_height_r         <= sprite_attr_height;
            end
        end
    end

    //////////////////////////////////////////////////////////////////////////
    // Fetcher
    //
    // Fetches the sprite's words into a one word buffer, each while the drawer is still drawing the one before. When the
    // drawer takes a sprite's last word the finder can start the next sprite, which is fetched while that word is drawn.
    // So with the bus free the drawer draws a pixel every clock, from sprite to sprite too.
    //////////////////////////////////////////////////////////////////////////

    // The sprite's last word on the line, from 0. A word is 4 pixels in 8bpp mode and 8 in 4bpp
    reg [3:0] last_word;
    always @* case (sprite_width_r)
        2'd0: last_word = sprite_mode_r ? 4'd1  : 4'd0;
        2'd1: last_word = sprite_mode_r ? 4'd3  : 4'd1;
        2'd2: last_word = sprite_mode_r ? 4'd7  : 4'd3;
        2'd3: last_word = sprite_mode_r ? 4'd15 : 4'd7;
    endcase

    // Address of the first word to fetch, which is the last on the line if the sprite's H flipped. Used on the clock
    // sprite_attr has the low half of the attributes
    wire [3:0] first_word = {4{sprite_hflip_r}};
    reg [14:0] line_addr_tmp;
    always @* case (sprite_width_r)
        2'd0: line_addr_tmp = sprite_attr_mode ? {8'b0, sprite_line_r, first_word[  0]} : {9'b0, sprite_line_r                 }; //  8 pixels
        2'd1: line_addr_tmp = sprite_attr_mode ? {7'b0, sprite_line_r, first_word[1:0]} : {8'b0, sprite_line_r, first_word[  0]}; // 16 pixels
        2'd2: line_addr_tmp = sprite_attr_mode ? {6'b0, sprite_line_r, first_word[2:0]} : {7'b0, sprite_line_r, first_word[1:0]}; // 32 pixels
        2'd3: line_addr_tmp = sprite_attr_mode ? {5'b0, sprite_line_r, first_word[3:0]} : {6'b0, sprite_line_r, first_word[2:0]}; // 64 pixels
    endcase

    reg        fetching_r,     fetching_next;      // has a sprite, until the drawer takes its last word
    reg        all_fetched_r,  all_fetched_next;   // the sprite's last word is in the buffer
    reg  [3:0] fetch_word_r,   fetch_word_next;
    reg [14:0] bus_addr_r,     bus_addr_next;
    reg        bus_strobe_r,   bus_strobe_next;
    reg [31:0] buffer_data_r;
    reg        buffer_valid_r, buffer_valid_next;
    reg        buffer_first_r, buffer_first_next;  // it's the sprite's first word

    // From the drawer
    wire       take_word;       // the drawer takes the buffered word this clock
    wire       take_word_soon;  // it will by the clock after next, when a word asked for now would arrive

    assign bus_addr   = bus_addr_r;
    assign bus_strobe = bus_strobe_r && !bus_ack;
    assign fetch_busy = fetching_r && !(take_word && all_fetched_r);

    // The bus can still ack a fetch that was given up at the end of the line
    wire word_arrived = bus_ack && bus_strobe_r;

    always @* begin
        fetching_next     = fetching_r;
        all_fetched_next  = all_fetched_r;
        fetch_word_next   = fetch_word_r;
        bus_addr_next     = bus_addr_r;
        bus_strobe_next   = bus_strobe_r;
        buffer_valid_next = buffer_valid_r;
        buffer_first_next = buffer_first_r;

        if (take_word) begin
            buffer_valid_next = 0;
            if (all_fetched_r)
                fetching_next = 0;
        end

        if (word_arrived) begin
            bus_strobe_next   = 0;
            bus_addr_next     = sprite_hflip_r ? bus_addr_r - 15'd1 : bus_addr_r + 15'd1;
            fetch_word_next   = fetch_word_r + 4'd1;
            all_fetched_next  = (fetch_word_r == last_word);
            buffer_valid_next = 1;
            buffer_first_next = (fetch_word_r == 0);
        end else if (fetching_r && !all_fetched_r && !bus_strobe_r) begin
            bus_strobe_next   = !buffer_valid_r || take_word || take_word_soon;
        end

        if (start_fetch) begin
            fetching_next     = 1;
            all_fetched_next  = 0;
            fetch_word_next   = 0;
            bus_addr_next     = {sprite_attr_addr, 3'b0} + line_addr_tmp;
            bus_strobe_next   = 1;
        end

        if (line_render_start || render_time_done) begin
            fetching_next     = 0;
            bus_strobe_next   = 0;
            buffer_valid_next = 0;
        end
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            fetching_r     <= 0;
            all_fetched_r  <= 0;
            fetch_word_r   <= 0;
            bus_addr_r     <= 0;
            bus_strobe_r   <= 0;
            buffer_data_r  <= 0;
            buffer_valid_r <= 0;
            buffer_first_r <= 0;
        end else begin
            fetching_r     <= fetching_next;
            all_fetched_r  <= all_fetched_next;
            fetch_word_r   <= fetch_word_next;
            bus_addr_r     <= bus_addr_next;
            bus_strobe_r   <= bus_strobe_next;
            buffer_valid_r <= buffer_valid_next;
            buffer_first_r <= buffer_first_next;
            if (word_arrived)
                buffer_data_r <= bus_rddata;
        end
    end

    //////////////////////////////////////////////////////////////////////////
    // Drawer
    //////////////////////////////////////////////////////////////////////////
    reg        drawing_r,     drawing_next;
    reg  [2:0] xcnt_r,        xcnt_next;       // pixel in the word
    reg  [9:0] linebuf_idx_r, linebuf_idx_next;
    reg [31:0] render_data_r;

    // Its own copy of what it needs of the sprite's attributes, as the fetcher can be on the next sprite
    reg        draw_mode_r;
    reg        draw_hflip_r;
    reg  [1:0] draw_z_r;
    reg  [3:0] draw_collision_mask_r;
    reg  [3:0] draw_palette_offset_r;

    wire [2:0] hflipped_xcnt = draw_hflip_r ? ~xcnt_r : xcnt_r;
    wire       last_pixel    = (xcnt_r[1:0] == 3) && (draw_mode_r || xcnt_r[2]);

    // A sprite that starts on the pixel being drawn now has to wait a clock: the line buffer would be read as it's
    // written, and give what was there before
    wire       wait_for_write = drawing_r && buffer_first_r && (sprite_x_r == linebuf_idx_r);

    assign take_word      = buffer_valid_r && (!drawing_r || last_pixel) && !wait_for_write;
    assign take_word_soon = drawing_r && !buffer_first_r && (xcnt_r[1:0] != 0) && (draw_mode_r || xcnt_r[2]);

    assign linebuf_rdidx = linebuf_idx_next;
    assign linebuf_wridx = linebuf_idx_r;

    // Select current pixel for 4bpp mode
    reg [3:0] cur_pixel_data_4bpp;
    always @* case (hflipped_xcnt[2:0])
        // Byte 0
        3'd0: cur_pixel_data_4bpp = render_data_r[7:4];
        3'd1: cur_pixel_data_4bpp = render_data_r[3:0];

        // Byte 1
        3'd2: cur_pixel_data_4bpp = render_data_r[15:12];
        3'd3: cur_pixel_data_4bpp = render_data_r[11:8];

        // Byte 2
        3'd4: cur_pixel_data_4bpp = render_data_r[23:20];
        3'd5: cur_pixel_data_4bpp = render_data_r[19:16];

        // Byte 3
        3'd6: cur_pixel_data_4bpp = render_data_r[31:28];
        3'd7: cur_pixel_data_4bpp = render_data_r[27:24];
    endcase

    // Select current pixel for 8bpp mode
    reg [7:0] cur_pixel_data_8bpp;
    always @* case (hflipped_xcnt[1:0])
        // Byte 0
        3'd0: cur_pixel_data_8bpp = render_data_r[7:0];

        // Byte 1
        3'd1: cur_pixel_data_8bpp = render_data_r[15:8];

        // Byte 2
        3'd2: cur_pixel_data_8bpp = render_data_r[23:16];

        // Byte 3
        3'd3: cur_pixel_data_8bpp = render_data_r[31:24];
    endcase

    // Select current pixel based on current color depth
    wire [7:0] tmp_pixel_color = draw_mode_r ? cur_pixel_data_8bpp : {4'b0, cur_pixel_data_4bpp};

    // Determine if pixel is transparent
    wire pixel_is_transparent = (tmp_pixel_color == 8'b0);

    // Apply palette offset
    wire [7:0] cur_pixel_color = {
        ((tmp_pixel_color[7:4] == 0 && tmp_pixel_color[3:0] != 0) ? draw_palette_offset_r : tmp_pixel_color[7:4]),
        tmp_pixel_color[3:0]
    };

    // Compose data to be written to line buffer
    assign linebuf_wrdata = {linebuf_rddata[15:12] | draw_collision_mask_r, 2'b0, draw_z_r, cur_pixel_color};

    // Determine if current pixel should be rendered
    wire dest_pixel_is_transparent = (linebuf_rddata[7:0] == 8'b0);
	wire render_pixel = !pixel_is_transparent && ((draw_z_r > linebuf_rddata[9:8]) || dest_pixel_is_transparent);

    // Determine collision for the current pixel
    wire [3:0] collision =
        linebuf_idx_r < 'd640 &&
        (!pixel_is_transparent && draw_collision_mask_r != 4'b0) ? (linebuf_rddata[15:12] & draw_collision_mask_r) : 4'b0;

    assign linebuf_wren = drawing_r && render_pixel;

    always @* begin
        drawing_next              = drawing_r;
        xcnt_next                 = xcnt_r;
        linebuf_idx_next          = linebuf_idx_r;
        sprcol_irq                = 0;
        cur_collision_mask_next   = cur_collision_mask_r;
        frame_collision_mask_next = frame_collision_mask_r;

        if (drawing_r) begin
            xcnt_next        = xcnt_r + 3'd1;
            linebuf_idx_next = linebuf_idx_r + 10'd1;
            if (last_pixel)
                drawing_next = 0;

            // Merge collision with current frame's collision mask
            cur_collision_mask_next = cur_collision_mask_r | collision;
        end

        if (take_word) begin
            drawing_next = 1;
            xcnt_next    = 0;
            if (buffer_first_r)
                linebuf_idx_next = sprite_x_r;
        end

        if (line_render_start || render_time_done) begin
            drawing_next = 0;
        end

        if (frame_done) begin
            sprcol_irq                = (cur_collision_mask_r != 4'b0);
            frame_collision_mask_next = cur_collision_mask_r;
            cur_collision_mask_next   = 4'b0;
        end
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            drawing_r              <= 0;
            xcnt_r                 <= 0;
            linebuf_idx_r          <= 0;
            render_data_r          <= 0;
            draw_mode_r            <= 0;
            draw_hflip_r           <= 0;
            draw_z_r               <= 0;
            draw_collision_mask_r  <= 0;
            draw_palette_offset_r  <= 0;
            cur_collision_mask_r   <= 0;
            frame_collision_mask_r <= 0;

        end else begin
            drawing_r              <= drawing_next;
            xcnt_r                 <= xcnt_next;
            linebuf_idx_r          <= linebuf_idx_next;
            cur_collision_mask_r   <= cur_collision_mask_next;
            frame_collision_mask_r <= frame_collision_mask_next;

            if (take_word) begin
                render_data_r         <= buffer_data_r;
                draw_mode_r           <= sprite_mode_r;
                draw_hflip_r          <= sprite_hflip_r;
                draw_z_r              <= sprite_z_r;
                draw_collision_mask_r <= sprite_collision_mask_r;
                draw_palette_offset_r <= sprite_palette_offset_r;
            end
        end
    end

endmodule
