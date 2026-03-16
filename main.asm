;=============================================================================
; FILE    : whack_a_mole.asm
; DEVICE  : ATmega328P @ 16 MHz (Arduino Nano v3)
;
; PROJECT : Whack-a-Mole Mini Game
;
; DESCRIPTION:
;   A real-time Whack-a-Mole game in pure AVR Assembly.
;   One of 5 red LEDs (PB0-PB4) lights randomly representing a "mole".
;   The player presses the matching button (PD3-PD7) to score a point.
;   Score and time remaining (30 s countdown) shown on TM1637 4-digit display.
;   Active buzzer on PB5 beeps on each correct hit.
;   INT0 (PD2) starts/resets the game at any time.
;   Timer1 CTC generates the 1 Hz game clock.
;   8-bit Galois LFSR (seeded from TCNT1 at button press) provides randomness.
;
; PORT USAGE:
;   Port D: PD2=INT0 start/reset, PD3-PD7=game buttons (INPUT)
;   Port B: PB0-PB4=LEDs, PB5=buzzer (OUTPUT)
;   Port C: PC0=TM1637 CLK, PC1=TM1637 DIO (OUTPUT/BIDIR)
;=============================================================================

.def  rZERO      = R1    ; permanent zero register (loaded in INIT, never changed)
.def  rSREG_SAVE = R2    ; Status Register, store flags eg. Zero flag, Carry flag
.def  rTMP       = R16   ; general-purpose temporary
.def  rTMP2      = R17   ; second temporary (BCD tens / loop helpers)
.def  rTMP3      = R18   ; third temporary (BCD units)
.def  rLOOP      = R19   ; loop counter (button scan, buzzer)
.def  rLOOP2     = R20   ; secondary loop counter (delay nesting)
.def  rLOOP3     = R21   ; tertiary loop counter (delay inner most)
.def  rBYTE      = R22   ; byte being transmitted to TM1637
.def  rBIT       = R23   ;  bit counter how many bit sent to TM1637
.def  rACK       = R24   ; ACK bit read back from TM1637 DIO line
.def  rSCORE     = R25   ; current game score

;=============================================================================
; SRAM DATA SEGMENT  (.dseg)
; All variables are in SRAM (starts at 0x0100 on ATmega328P).
; there are only 32 registers
;=============================================================================
.dseg
.org 0x0100

display_buf:    .byte 4   ; segment codes for 4 digits sent to TM1637
						  ; index 0-1 store current score
						  ; index 2-3 store time left

game_active:    .byte 1   ; 0=gameover, 1=game running
score_val:      .byte 1   ; player score 0-99
time_left:      .byte 1   ; seconds remaining (30-0)
lfsr_state:     .byte 1   ; current LFSR
active_led:     .byte 1   ; currently lit LED (0=PB0, 1=PB1 …, 4=PB4)
btn_pending:    .byte 1   ; 0=wait to be press, 1=wait to be release
;=============================================================================
; CODE SEGMENT  (.cseg)
; INTERRUPT VECTOR TABLE  (org 0x0000)
; ATmega328P has 26 interrupt vectors, each 2 bytes wide.
; Every unused vector must point somewhere safe (DUMMY_ISR) to prevent
; accidental execution of random code if a spurious interrupt fires.
;=============================================================================
.cseg
.org 0x0000
    rjmp INIT               ; RESET — first instruction executed after power-on

.org 0x0002
    rjmp ISR_INT0           ; INT0 — external interrupt PD2 (Start/Reset button)

.org 0x0004
    rjmp DUMMY_ISR          ; INT1 — unused

.org 0x0006
    rjmp DUMMY_ISR          ; PCINT0 — unused

.org 0x0008
    rjmp DUMMY_ISR          ; PCINT1 — unused

.org 0x000A
    rjmp ISR_PCINT2         ; PCINT2 — game buttons PD3-PD7

.org 0x000C
    rjmp DUMMY_ISR          ; WDT — unused

.org 0x000E
    rjmp DUMMY_ISR          ; TIMER2 COMPA — unused

.org 0x0010
    rjmp DUMMY_ISR          ; TIMER2 COMPB — unused

.org 0x0012
    rjmp DUMMY_ISR          ; TIMER2 OVF — unused

.org 0x0014
    rjmp DUMMY_ISR          ; TIMER1 CAPT — unused

.org 0x0016
    rjmp ISR_TIMER1         ; TIMER1 COMPA — 1-second game clock tick

.org 0x0018
    rjmp DUMMY_ISR          ; TIMER1 COMPB — unused

.org 0x001A
    rjmp DUMMY_ISR          ; TIMER1 OVF — unused

.org 0x001C
    rjmp DUMMY_ISR          ; TIMER0 COMPA — unused

.org 0x001E
    rjmp DUMMY_ISR          ; TIMER0 COMPB — unused

.org 0x0020
    rjmp DUMMY_ISR          ; TIMER0 OVF — unused

.org 0x0022
    rjmp DUMMY_ISR          ; SPI STC — unused

.org 0x0024
    rjmp DUMMY_ISR          ; USART RX — unused

.org 0x0026
    rjmp DUMMY_ISR          ; USART UDRE — unused

.org 0x0028
    rjmp DUMMY_ISR          ; USART TX — unused

.org 0x002A
    rjmp DUMMY_ISR          ; ADC — unused

.org 0x002C
    rjmp DUMMY_ISR          ; EE READY — unused

.org 0x002E
    rjmp DUMMY_ISR          ; ANALOG COMP — unused

.org 0x0030
    rjmp DUMMY_ISR          ; TWI — unused

.org 0x0032
    rjmp DUMMY_ISR          ; SPM READY — unused

;=============================================================================
; SEGMENT LOOKUP TABLE
; Stored in flash (program memory) using .db directives.
; Index 0-9 ? digit segment codes; index 10 ? dash (-)
;
; TM1637 is common cathode, active HIGH
;  Digit   A B C D E F G   Hex
;    0     1 1 1 1 1 1 0   0x3F
;    1     0 1 1 0 0 0 0   0x06
;    2     1 1 0 1 1 0 1   0x5B
;    3     1 1 1 1 0 0 1   0x4F
;    4     0 1 1 0 0 1 1   0x66
;    5     1 0 1 1 0 1 1   0x6D
;    6     1 0 1 1 1 1 1   0x7D
;    7     1 1 1 0 0 0 0   0x07
;    8     1 1 1 1 1 1 1   0x7F
;    9     1 1 1 1 0 1 1   0x6F
;   dash   0 0 0 0 0 0 1   0x40  (only segment G — middle bar)
;=============================================================================
.org 0x0060             ; place table after all interrupt vectors
SEG_TABLE:
    .db 0x3F, 0x06      ; 0, 1
    .db 0x5B, 0x4F      ; 2, 3
    .db 0x66, 0x6D      ; 4, 5
    .db 0x7D, 0x07      ; 6, 7
    .db 0x7F, 0x6F      ; 8, 9
    .db 0x40, 0x40      ; dash (-), padding byte (table must be even-length)

;=============================================================================
; INITIALIZATION ROUTINE  (label: INIT)
;
; Executed once immediately after reset.
;=============================================================================
INIT:
    ;------------------------------------------------------------------
    ; 1. Set up Stack Pointer for cpu to automatically use
    ; The stack grows downward from RAMEND (0x08FF on ATmega328P)
    ;------------------------------------------------------------------
    ldi  rTMP, high(RAMEND)   ; upper byte
    out  SPH, rTMP
    ldi  rTMP, low(RAMEND)    ; lower byte
    out  SPL, rTMP
  
    clr  rZERO                ; 2. Initialize permanent zero register

    ;------------------------------------------------------------------
    ; 3. Configure Port B: PB0-PB4 (LED), PB5 (buzzer) to be output
    ;------------------------------------------------------------------
    ldi  rTMP, 0b00111111   
    out  DDRB, rTMP
    clr  rTMP
    out  PORTB, rTMP        ; all LEDs off, buzzer silent

    ;------------------------------------------------------------------
    ; 4. Configure Port C: PC0 (CLK), PC1 (DIO) to be out (initially)
    ;------------------------------------------------------------------
    ldi  rTMP, 0b00000011
    out  DDRC, rTMP
    ldi  rTMP, 0b00111111
    out  PORTC, rTMP        ; CLK=1, DIO=1 (both idle HIGH per TM1637 spec)

    ;------------------------------------------------------------------
    ; 5. Configure Port D: PD2-PD7 (buttons) to be input
    ;------------------------------------------------------------------
    clr  rTMP
    out  DDRD,  rTMP        ; all Port D = input
    out  PORTD, rTMP

    ;------------------------------------------------------------------
    ; 6. Configure Timer1 in CTC mode for 1 Hz tick
    ;
    ; CTC (Clear Timer on Compare):
    ;   - Timer counts from 0 to OCR1A, then resets to 0 and fires COMPA ISR.
    ;   - Period = (OCR1A + 1) * prescaler / F_CPU
    ;   - For 1 Hz: OCR1A = (16,000,000 / 1024) - 1 = 15624
    ;------------------------------------------------------------------
    clr  rTMP
    sts  TCCR1A, rTMP		;disable
    ldi  rTMP, (1<<WGM12)|(1<<CS12)|(1<<CS10) ;equal to rTMP = 0b00001101
    sts  TCCR1B, rTMP		;timer count every 15625 clock

    ldi  rTMP, high(15624)
    sts  OCR1AH, rTMP       ; MUST write high byte first (ATmega328P requirement)
    ldi  rTMP, low(15624)
    sts  OCR1AL, rTMP

    ldi  rTMP, (1<<OCIE1A)	
    sts  TIMSK1, rTMP       ; enable Timer1 Compare Match A interrupt 0b00000010

    ;------------------------------------------------------------------
    ; 7. Configure INT0
    ;------------------------------------------------------------------
    ldi  rTMP, (1<<ISC01)|(1<<ISC00)   
    sts  EICRA, rTMP					; set to mode rising edge (ISC01=1, ISC00=1)
    ldi  rTMP, (1<<INT0)
    out  EIMSK, rTMP					; enable interupt INT0

	ldi  rTMP, (1<<PCIE2)   ; enable interrupt Port D
    sts  PCICR, rTMP
    ldi  rTMP, 0b11111000   ; monitor only PD3-PD7
    sts  PCMSK2, rTMP

    ldi  rTMP, (1<<SE)      ; SE = Sleep Enable bit
    out  SMCR, rTMP         ; enable sleep mode

    ;------------------------------------------------------------------
    ; 8. Initialize SRAM variables
    ;------------------------------------------------------------------
    ldi  XL, low(game_active)
    ldi  XH, high(game_active)
    st   X+, rZERO          ; game_active = 0 (idle)
    st   X+, rZERO          ; score_val   = 0
    ldi  rTMP, 30
    st   X+, rTMP           ; time_left   = 30
    ldi  rTMP, 0xA5         ; initial LFSR seed (non-zero placeholder)
    st   X+, rTMP           ; lfsr_state
    st   X+, rZERO          ; active_led  = 0
    st   X+, rZERO          ; btn_pending = 0
    ;------------------------------------------------------------------
    ; 9. Show "-- --" on TM1637 (waiting for Start press)
    ; Dash segment code = 0x40 (only segment G, the middle bar).
    ; Colon is also ON (bit7 of display_buf[1]).
    ;------------------------------------------------------------------
    ldi  XL, low(display_buf)
    ldi  XH, high(display_buf)
    ldi  rTMP, 0x40
    st   X+, rTMP           ; display_buf[0] = dash (score tens)
    ldi  rTMP, 0xC0         ; 0x40 | 0x80 = dash + colon bit ON
    st   X+, rTMP           ; display_buf[1] = dash + colon
    ldi  rTMP, 0x40
    st   X+, rTMP           ; display_buf[2] = dash (time tens)
    st   X+, rTMP           ; display_buf[3] = dash (time units)
    rcall TM1637_SendAll

    sei	   ; 10. Enable global interrupts then the CPU will respond to enabled interrupt requests

    rjmp MAIN

;=============================================================================
; INT0 ISR  (label: ISR_INT0)
;
; Triggered by rising edge on PD2 (Start/Reset button).
; Resets all game state, seeds the LFSR from hardware timer, starts game.
;=============================================================================
ISR_INT0:
    in   rSREG_SAVE, SREG       ; save Status Register (flags: Z, C, N, V, H, T, I)
    ldi  rTMP3, 5           ; repeat loop 5 tivme

DEBOUNCE_OUTER:				; outter loop count
    ldi  rTMP2, 100         
DEBOUNCE_MID:				; middle loop count
    ldi  rLOOP, 255         
DEBOUNCE_INN:				; inner loop count
    dec  rLOOP              ; rLoop -= 1
    brne DEBOUNCE_INN       ; branch if not equal = 0

    dec  rTMP2				; rTMP2 -= 1 
    brne DEBOUNCE_MID		; branch if not equal = 0
    
	dec  rTMP3				; rTMP -= 1
    brne DEBOUNCE_OUTER		; branch if not equal = 0

    sbis PIND, 2			; skip if PD2 is HIGH (still pressed) 
    rjmp ISR_INT0_EXIT		; pin is LOW = was a bounce = ignore

ISR_INT0_VALID:
    ;------------------------------------------------------------------
    ; 1. Seed LFSR FIRST while Timer1 is still running freely
    ;------------------------------------------------------------------
    lds  rTMP, TCNT1L		; get timer value to use as pseudo-random seed
    cpi  rTMP, 0			; compare if it equal 0
    brne SEED_OK			; if not go to SEED_OK
    ldi  rTMP, 0xAB         ; if yes then rTMP = 0xAB

SEED_OK:
    sts  lfsr_state, rTMP
    ;------------------------------------------------------------------
    ; 2. Reset game state
    ;------------------------------------------------------------------
    clr  rSCORE
    sts  score_val, rSCORE  ; score = 0
    ldi  rTMP, 30
    sts  time_left, rTMP    ; time = 30 seconds

    ;------------------------------------------------------------------
    ; 3. Reset Timer1 counter so first tick is exactly 1 second away
    ;------------------------------------------------------------------
    clr  rTMP
    sts  TCNT1H, rTMP       ; write HIGH byte first (ATmega328P requirement)
    sts  TCNT1L, rTMP       ; Timer1 counter = 0

    ;------------------------------------------------------------------
    ; 4. Clear any pending Timer1 interrupt flag
    ;------------------------------------------------------------------
    ldi  rTMP, (1<<OCF1A)
    sts  TIFR1, rTMP		; clear OCF1A flag

    ;------------------------------------------------------------------
    ; 5. Start game
    ;------------------------------------------------------------------
    ldi  rTMP, 1
    sts  game_active, rTMP  ; game_active = TRUE

    ; reset btn_pending everytime game start
    clr  rTMP
    sts  btn_pending, rTMP  ; btn_pending = 0

    ;------------------------------------------------------------------
    ; 6. Run LFSR once to pick the first LED
    ;------------------------------------------------------------------
    rcall LFSR_STEP         ; returns rTMP = 0..4 (LED index)
    sts  active_led, rTMP
    rcall UPDATE_LEDS       ; light that LED

    ;------------------------------------------------------------------
    ; 7. Update display: "00:30"
    ;------------------------------------------------------------------
    rcall BUILD_DISPLAY
    rcall TM1637_SendAll

ISR_INT0_EXIT:
    out  SREG, rSREG_SAVE   ; restore flags
    reti

;=============================================================================
; TIMER1 COMPA ISR  (label: ISR_TIMER1)
;
; Fires every 1 second (when Timer1 reaches OCR1A = 15624).
; Decrements the game countdown, updates display, handles game-over.
;=============================================================================
ISR_TIMER1:
    in   rSREG_SAVE, SREG

    ;------------------------------------------------------------------
    ; Guard: if game is not active, nothing to do
    ;------------------------------------------------------------------
    lds  rTMP, game_active
    cpi  rTMP, 0
    breq ISR_T1_EXIT        ; game_active == 0 ? reti immediately

    ;------------------------------------------------------------------
    ; Decrement time counter
    ;------------------------------------------------------------------
    lds  rTMP, time_left
    dec  rTMP
    sts  time_left, rTMP

    ;------------------------------------------------------------------
    ; Check for game over
    ;------------------------------------------------------------------
    cpi  rTMP, 0
    breq ISR_T1_GAMEOVER

    ; Still time left: rebuild display and continue
    rcall BUILD_DISPLAY
    rcall TM1637_SendAll
    rjmp ISR_T1_EXIT

ISR_T1_GAMEOVER:
    ; Turn off all LEDs (PB0-PB4); leave PB5 (buzzer) low too
    clr  rTMP
    out  PORTB, rTMP

    ; Freeze game state
    clr  rTMP
    sts  game_active, rTMP  ; game_active = FALSE

    rcall BUILD_DISPLAY     ; time_left = 0 -> shows 00 on right
    rcall TM1637_SendAll

ISR_T1_EXIT:
    out  SREG, rSREG_SAVE
    reti

;=============================================================================
; BUILD_DISPLAY subroutine
;
; Reads score_val and time_left from SRAM.
; Converts each to BCD tens/units.
; Looks up TM1637 segment codes from SEG_TABLE.
; Stores result in display_buf[0..3] with colon bit always set on byte[1].
;
; This subroutine is called from: ISR_INT0, ISR_TIMER1, MAIN loop.
; Clobbers: rTMP, rTMP2, rTMP3, XL, XH, ZL, ZH
;=============================================================================
BUILD_DISPLAY:
    ;------ Score: load ? BCD convert ? lookup ? store ------
    lds  rTMP, score_val
    rcall BCD_CONVERT       ; rTMP2 = tens digit, rTMP3 = units digit

    ldi  XL, low(display_buf)
    ldi  XH, high(display_buf)

    ; Score tens segment code
    ldi  ZL, low(SEG_TABLE<<1)   ; Z = byte address (<<1 converts word to byte addr)
    ldi  ZH, high(SEG_TABLE<<1)
    add  ZL, rTMP2
    adc  ZH, rZERO          ; Z = SEG_TABLE + tens_digit
    lpm  rTMP, Z            ; load segment code from flash
    st   X+, rTMP           ; display_buf[0] = score tens

    ; Score units segment code (with colon bit)
    ldi  ZL, low(SEG_TABLE<<1)
    ldi  ZH, high(SEG_TABLE<<1)
    add  ZL, rTMP3
    adc  ZH, rZERO
    lpm  rTMP, Z
    ori  rTMP, 0x80         ; bit7 = 1 ? colon ON on TM1637 digit position 1
    st   X+, rTMP           ; display_buf[1] = score units + colon

    ;------ Time: load -> BCD convert -> lookup -> store ------
    lds  rTMP, time_left
    rcall BCD_CONVERT

    ; Time tens segment code
    ldi  ZL, low(SEG_TABLE<<1)
    ldi  ZH, high(SEG_TABLE<<1)
    add  ZL, rTMP2
    adc  ZH, rZERO
    lpm  rTMP, Z
    st   X+, rTMP           ; display_buf[2] = time tens

    ; Time units segment code
    ldi  ZL, low(SEG_TABLE<<1)
    ldi  ZH, high(SEG_TABLE<<1)
    add  ZL, rTMP3
    adc  ZH, rZERO
    lpm  rTMP, Z
    st   X+, rTMP           ; display_buf[3] = time units

    ret

;=============================================================================
; UPDATE_LEDS subroutine
;=============================================================================
UPDATE_LEDS:
    lds  rTMP, active_led   ; Reads active_led (0-4) from SRAM.
    ldi  rLOOP, 0x01        ; start with bit 0 (PB0)

UL_SHIFT_LOOP:
    cpi  rTMP, 0
    breq UL_DONE            ; shifted enough times (rTMP = 0)
    lsl  rLOOP              ; shift bit left (PB0 -> PB1 -> PB2 …)
    dec  rTMP				; rTmp -= 1
    rjmp UL_SHIFT_LOOP

UL_DONE:
    ; Read PORTB to preserve buzzer state (PB5), then write new LED pattern
    in   rTMP, PORTB
    andi rTMP, 0b00100000   ; keep only PB5 bit
    or   rLOOP, rTMP        ; combine new LED bit with PB5
    out  PORTB, rLOOP		; Sets exactly one of PB0-PB4 HIGH, all others LOW.
    ret

;=============================================================================
; LFSR_STEP subroutine  — 8-bit Galois LFSR
;
; ALGORITHM (Galois form, polynomial x^8 + x^6 + x^5 + x^4 + 1):
;   1. If LSB of current state == 1:  new_state = (state >> 1) XOR 0xB8
;   2. If LSB == 0:                   new_state = (state >> 1)
;
; Output: rTMP = LED index (0-4), lfsr_state updated in SRAM
;=============================================================================
LFSR_STEP:
    lds  rTMP, lfsr_state   ; load current LFSR state

    lsr  rTMP               ; shift right 1 and the LSB will be store in Carry bit
    brcc LFSR_SKIP_FB       ; Branch if Carry Cleared if Carry=0 , no feedback
    ldi  rTMP2, 0xB8		; Carry bit = 1, set rTMP2 = 0xB8
    eor  rTMP, rTMP2        ; apply feedback taps (XOR with polynomial mask)
LFSR_SKIP_FB:
    sts  lfsr_state, rTMP   ; save new LFSR state

    ; ---- Map LFSR value to range 0-4 using repeated subtraction ----
    ; Result of LFSR is 1-255 (never 0 for maximal LFSR).
    
LFSR_MOD:
    cpi  rTMP, 5			
    brlo LFSR_MOD_DONE
    subi rTMP, 5			; subtract 5 repeatedly until result < 5.
    rjmp LFSR_MOD
LFSR_MOD_DONE:
    ret                     ; rTMP = 0, 1, 2, 3, or 4

;=============================================================================
; BCD_CONVERT subroutine
;
; Splits an 8-bit binary value (0-99) into two decimal digits.
;
; METHOD: Repeated subtraction of 10 (simulates integer division by 10).
; WHY not use DIV? ATmega328P has no hardware divide instruction.
; The only way to divide is repeated subtraction or a lookup table.
; For values 0-99, subtraction loops at most 9 times — very fast.
;
; Input:  rTMP = value (0-99)
; Output: rTMP2 = tens digit (0-9)
;         rTMP3 = units digit (0-9)
; Clobbers: rTMP (modified to hold remainder)
;=============================================================================
BCD_CONVERT:
    clr  rTMP2              ; tens counter = 0
BCD_LOOP:
    cpi  rTMP, 10
    brlo BCD_DONE           ; if rTMP < 10, no more tens to count
    subi rTMP, 10           ; subtract one ten
    inc  rTMP2              ; count it
    rjmp BCD_LOOP
BCD_DONE:
    mov  rTMP3, rTMP        ; units = remaining value after all subtractions
    ret

;=============================================================================
; BUZZER_BEEP subroutine
;
; Generates a ~1 kHz square wave on PB5 for ~100 ms (active buzzer).
;=============================================================================
BUZZER_BEEP:
    ldi  rLOOP, 200         ; 200 toggles total

BEEP_TOGGLE:
    ; Toggle PB5 using read-modify-write (preserves LED state on PB0-PB4)
    in   rTMP, PORTB
    ldi  rTMP2, (1<<5)		; PB5
    eor  rTMP, rTMP2        ; flip PB5
    out  PORTB, rTMP

    ; ---- 500 us delay ----
    ; Two nested loops to achieve ~7980 cycles = 498.75 us
    ldi  rLOOP2, 20         ; outer: 20 iterations
BEEP_DELAY_OUTER:
    ldi  rLOOP3, 133        ; inner: 133 iterations 3 cycles = 399 cycles
BEEP_DELAY_INNER:
    dec  rLOOP3
    brne BEEP_DELAY_INNER   ; 2 cycles taken, 1 cycle fall-through
    dec  rLOOP2             ; 1 cycle
    brne BEEP_DELAY_OUTER   ; 2/1 cycles

    dec  rLOOP
    brne BEEP_TOGGLE        ; loop 200 times

    ; Ensure PB5 is LOW (buzzer off) after beep
    in   rTMP, PORTB
    andi rTMP, ~(1<<5)    ; clear PB5 bit
    out  PORTB, rTMP
    ret

;=============================================================================
; TM1637 DRIVER SUBROUTINES
;
; CLK (PC0) is always driven by the ATmega328P (master).
; DIO (PC1) is output during data transmission, input during ACK reception.
;
; PROTOCOL OVERVIEW:
;   START: DIO goes LOW while CLK is HIGH
;   DATA:  8 bits sent LSB first; CLK toggles for each bit
;   ACK:   DIO released (input), CLK pulses once, master reads DIO
;   STOP:  DIO goes HIGH while CLK is HIGH
;=============================================================================

;-----------------------------------------------------------------------------
; TM1637_Start
; Generates START condition: DIO falls while CLK is HIGH.
;-----------------------------------------------------------------------------
TM1637_Start:
    sbi  DDRC, 1            ; ensure DIO is OUTPUT
    sbi  PORTC, 1           ; DIO = HIGH
    sbi  PORTC, 0           ; CLK = HIGH
    nop
    nop
    nop
    nop                     ; hold HIGH for setup time
    cbi  PORTC, 1           ; DIO = LOW  (START: DIO falls while CLK high)
    nop
    nop
    cbi  PORTC, 0           ; CLK = LOW  (ready to clock data)
    nop
    nop
    ret

;-----------------------------------------------------------------------------
; TM1637_Stop
; Generates STOP condition: DIO rises while CLK is HIGH.
;-----------------------------------------------------------------------------
TM1637_Stop:
    sbi  DDRC, 1            ; DIO = OUTPUT
    cbi  PORTC, 1           ; DIO = LOW first (ensure clean STOP)
    nop
    nop
    sbi  PORTC, 0           ; CLK = HIGH
    nop
    nop
    nop
    nop
    sbi  PORTC, 1           ; DIO = HIGH  (STOP: DIO rises while CLK high)
    nop
    nop
    ret

;-----------------------------------------------------------------------------
; TM1637_WriteByte
; Sends 8 bits from rBYTE to TM1637, LSB first.
;
; Input:  rBYTE = byte to transmit
; Output: rACK  = ACK byte from TM1637 (bit 1 = DIO state; 0=ACK, 1=NACK)
;-----------------------------------------------------------------------------
TM1637_WriteByte:
    ldi  rBIT, 8            ; 8 bits to send

TM1637_WB_BIT:
    cbi  PORTC, 0           ; CLK = LOW (data must be stable before CLK rises)
    nop
    nop
    ; Set DIO according to current LSB of rBYTE
    sbrc rBYTE, 0           ; if bit0 == 0, skip the "set DIO HIGH" instruction
    rjmp TM1637_DIO_HIGH
    cbi  PORTC, 1           ; DIO = LOW (bit = 0)
    rjmp TM1637_DIO_DONE
TM1637_DIO_HIGH:
    sbi  PORTC, 1           ; DIO = HIGH (bit = 1)
TM1637_DIO_DONE:
    nop
    nop
    sbi  PORTC, 0           ; CLK = HIGH (TM1637 samples DIO on rising CLK edge)
    nop
    nop
    nop
    nop
    lsr  rBYTE              ; shift right: next bit becomes LSB
    dec  rBIT
    brne TM1637_WB_BIT

    ; ---- Read ACK bit ----
    ; Release DIO: set PC1 as input so TM1637 can pull it LOW (= ACK).
    cbi  PORTC, 0           ; CLK = LOW (needed before ACK cycle)
    cbi  DDRC,  1           ; PC1 = INPUT (release DIO, let TM1637 drive it)
    sbi  PORTC, 1           ; enable weak internal pull-up on PC1
    nop
    nop
    nop
    nop
    sbi  PORTC, 0           ; CLK = HIGH (TM1637 holds DIO LOW during ACK)
    nop
    nop
    in   rACK, PINC         ; read DIO state (bit1: 0=ACK, 1=NACK)
    cbi  PORTC, 0           ; CLK = LOW (end ACK cycle)
    ; Restore DIO as OUTPUT
    sbi  DDRC, 1            ; PC1 = OUTPUT again
    cbi  PORTC, 1           ; DIO = LOW before returning
    ret

;-----------------------------------------------------------------------------
; TM1637_SendAll
;
; Sends a complete display update for all 4 digits + colon in one transaction..
;
; Clobbers: rBYTE, rBIT, rACK, XL, XH, rLOOP2
;-----------------------------------------------------------------------------
TM1637_SendAll:
    ; ---- Phase 1: Set data write mode ----
    rcall TM1637_Start
    ldi  rBYTE, 0x40        ; 0x40 = data write command, auto-increment address
    rcall TM1637_WriteByte
    rcall TM1637_Stop

    ; ---- Phase 2: Send address + 4 digit bytes ----
    rcall TM1637_Start
    ldi  rBYTE, 0xC0        ; 0xC0 = address command, start at digit 0 (GRID1)
    rcall TM1637_WriteByte

    ldi  XL, low(display_buf)
    ldi  XH, high(display_buf)
    ldi  rLOOP2, 4          ; 4 bytes to send
TM1637_SEND_LOOP:
    ld   rBYTE, X+          ; load next byte from display_buf
    rcall TM1637_WriteByte
    dec  rLOOP2
    brne TM1637_SEND_LOOP

    rcall TM1637_Stop

    ; ---- Phase 3: Display control (ON + max brightness) ----
    rcall TM1637_Start
    ldi  rBYTE, 0x8F        ; 0x88 | 0x07: display ON (bit3), brightness=7 (bits2:0)
    rcall TM1637_WriteByte
    rcall TM1637_Stop
    ret


MAIN:
	sleep				; CPU waiting interrupt
	rjmp MAIN               

;=============================================================================
; PCINT2 ISR  (label: ISR_PCINT2)
; Triggered by any change on PD3-PD7 (game buttons)
;=============================================================================
ISR_PCINT2:
    in   rSREG_SAVE, SREG
    push rTMP
    push rTMP2
    push rTMP3
    push rLOOP
    push rLOOP2
    push rLOOP3
    push XL
    push XH
    push ZL
    push ZH

    ; game active or not?
    lds  rTMP, game_active
    cpi  rTMP, 0
    breq PCINT2_EXIT

    ; read button PD3-PD7
    in   rTMP, PIND
    andi rTMP, 0b11111000

    lds  rTMP2, btn_pending		; check flag
    cpi  rTMP2, 1
    breq PCINT2_CHECK_RELEASE   ; flag=1 = wait to be release

    cpi  rTMP, 0
    breq PCINT2_EXIT        ; no button press

    ; find index button that be press
    ldi  rLOOP, 0
PCINT2_SCAN:
    sbrc rTMP, 3
    rjmp PCINT2_BTN_FOUND
    lsr  rTMP
    inc  rLOOP
    cpi  rLOOP, 5
    brlo PCINT2_SCAN
    rjmp PCINT2_EXIT

PCINT2_BTN_FOUND:
    ; compare to active_led
    lds  rTMP, active_led
    cp   rLOOP, rTMP
    brne PCINT2_EXIT        ; wrong button -> exit

    ; correct button -> increase score
    lds  rSCORE, score_val
    cpi  rSCORE, 99
    breq PCINT2_SET_FLAG
    inc  rSCORE
    sts  score_val, rSCORE

PCINT2_SET_FLAG:
    ldi  rTMP, 1
    sts  btn_pending, rTMP      ; set flag wait to be release
    rjmp PCINT2_EXIT            

    ; if release 
PCINT2_CHECK_RELEASE:
    cpi  rTMP, 0
    brne PCINT2_EXIT            ;still press then exit

    clr  rTMP					;clear flag if release
    sts  btn_pending, rTMP

    rcall BUZZER_BEEP

    lds  rTMP, game_active
    cpi  rTMP, 0
    breq PCINT2_EXIT

    rcall LFSR_STEP
    sts  active_led, rTMP
    rcall UPDATE_LEDS
    rcall BUILD_DISPLAY
    rcall TM1637_SendAll

PCINT2_EXIT:
    pop  ZH
    pop  ZL
    pop  XH
    pop  XL
    pop  rLOOP3
    pop  rLOOP2
    pop  rLOOP
    pop  rTMP3
    pop  rTMP2
    pop  rTMP
    out  SREG, rSREG_SAVE
    reti

;=============================================================================
; DUMMY ISR  (label: DUMMY_ISR) Handles all unused interrupt vectors.
;=============================================================================
DUMMY_ISR:
    reti

;=============================================================================
; END OF PROGRAM
;=============================================================================