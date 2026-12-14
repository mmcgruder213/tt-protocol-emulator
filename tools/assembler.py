#!/usr/bin/env python3
"""Assembler for the programmable protocol emulator core.

Usage:
    assembler.py program.asm [-o program.bin] [--hex program.hex]

Input syntax:
    ; comment
    .equ NAME expression     ; define a constant
    label:                   ; define a label
        MNEMONIC operands    ; one instruction per line

Expressions may use integers (decimal, 0x.., 0b..), .equ constants,
labels (for jump/call targets), and + - * // % parentheses.

Output .bin is the byte stream to send after host command 0x01
(16-bit words, MSB first). --hex writes one 16-bit word per line.
Programs are limited to 64 instructions.
"""

import argparse
import re
import sys

MAX_WORDS = 64


class AsmError(Exception):
    pass


def eval_expr(expr, symbols, where):
    expr = expr.strip()
    if not expr:
        raise AsmError(f"{where}: empty expression")
    # Only allow a safe subset of Python expression syntax.
    if not re.fullmatch(r"[A-Za-z0-9_+\-*/%() \t]+", expr):
        raise AsmError(f"{where}: bad expression {expr!r}")
    try:
        return int(eval(expr, {"__builtins__": {}}, dict(symbols)))  # noqa: S307
    except Exception as exc:
        raise AsmError(f"{where}: cannot evaluate {expr!r}: {exc}") from exc


def parse(source):
    """Return (equ_symbols, [(label_or_none, mnemonic, operands, lineno)])."""
    symbols = {}
    items = []
    for lineno, raw in enumerate(source.splitlines(), 1):
        line = raw.split(";", 1)[0].strip()
        if not line:
            continue
        if line.lower().startswith(".equ"):
            rest = line[4:].strip()
            parts = rest.split(None, 1)
            if len(parts) != 2:
                raise AsmError(f"line {lineno}: .equ needs NAME and value")
            name, expr = parts
            symbols[name] = eval_expr(expr, symbols, f"line {lineno}")
            continue
        label = None
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*):\s*(.*)$", line)
        if m:
            label, line = m.group(1), m.group(2).strip()
            if not line:
                items.append((label, None, "", lineno))
                continue
        parts = line.split(None, 1)
        mnemonic = parts[0].upper()
        operands = parts[1].strip() if len(parts) > 1 else ""
        items.append((label, mnemonic, operands, lineno))
    return symbols, items


def encode(mnemonic, operands, symbols, where):
    ops = [o.strip() for o in operands.split(",")] if operands else []

    def imm(idx=0, bits=8):
        if idx >= len(ops):
            raise AsmError(f"{where}: {mnemonic} needs an operand")
        value = eval_expr(ops[idx], symbols, where)
        if not 0 <= value < (1 << bits):
            raise AsmError(f"{where}: value {value} does not fit in {bits} bits")
        return value

    def pin(idx=0):
        value = imm(idx, 3)
        return value

    if mnemonic == "NOP":
        return 0x0000
    if mnemonic == "RET":
        return 0x0001
    if mnemonic == "CALL":
        return 0x0800 | imm(0, 6)
    if mnemonic == "OUT":
        return 0x1000 | imm()
    if mnemonic == "DIR":
        return 0x2000 | imm()
    if mnemonic == "OD":
        return 0x3000 | imm()
    if mnemonic == "WAIT":
        return 0x4000 | imm(0, 12)
    if mnemonic == "WAITPIN":
        if len(ops) != 2:
            raise AsmError(f"{where}: WAITPIN needs pin, level")
        return 0x5000 | (pin(0) << 9) | (imm(1, 1) << 8)
    if mnemonic == "JMP":
        return 0x6000 | imm(0, 6)
    if mnemonic == "JFLAG":
        return 0x7000 | imm(0, 6)
    if mnemonic == "JNFLAG":
        return 0x8000 | imm(0, 6)
    if mnemonic == "LOAD":
        return 0x9000 | imm()
    if mnemonic == "SHL":
        return 0xA000
    if mnemonic == "SHR":
        return 0xA001
    if mnemonic == "SHIN":
        return 0xB000 | pin()
    if mnemonic == "SHINR":
        return 0xB008 | pin()
    if mnemonic == "SETCNT":
        return 0xC000 | imm()
    if mnemonic == "DJNZ":
        return 0xD000 | imm(0, 6)
    if mnemonic == "SET":
        return 0xE000 | pin()
    if mnemonic == "CLR":
        return 0xE400 | pin()
    if mnemonic == "OUTFLAG":
        return 0xE800 | pin()
    if mnemonic == "OUTMSB":
        return 0xEC00 | pin()
    if mnemonic == "HALT":
        return 0xF000
    raise AsmError(f"{where}: unknown mnemonic {mnemonic!r}")


def assemble(source):
    """Assemble source text to a list of 16-bit words."""
    symbols, items = parse(source)
    # Pass 1: assign addresses to labels.
    addr = 0
    for label, mnemonic, _ops, lineno in items:
        if label is not None:
            if label in symbols:
                raise AsmError(f"line {lineno}: duplicate label {label!r}")
            symbols[label] = addr
        if mnemonic is not None:
            addr += 1
    if addr > MAX_WORDS:
        raise AsmError(f"program has {addr} instructions, max is {MAX_WORDS}")
    # Pass 2: encode.
    words = []
    for _label, mnemonic, operands, lineno in items:
        if mnemonic is None:
            continue
        words.append(encode(mnemonic, operands, symbols, f"line {lineno}"))
    return words


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("input", help="assembly source file")
    parser.add_argument("-o", "--output", help="binary output (default: input stem .bin)")
    parser.add_argument("--hex", help="also write hex words, one per line")
    args = parser.parse_args(argv)

    with open(args.input) as f:
        source = f.read()
    try:
        words = assemble(source)
    except AsmError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    out_path = args.output or re.sub(r"\.asm$", "", args.input) + ".bin"
    with open(out_path, "wb") as f:
        for word in words:
            f.write(word.to_bytes(2, "big"))
    if args.hex:
        with open(args.hex, "w") as f:
            for word in words:
                f.write(f"{word:04x}\n")
    print(f"{args.input}: {len(words)} instructions -> {out_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
