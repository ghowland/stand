#!/usr/bin/env python3
"""Convert Lean 4 NDJSON export format to stand text export format."""

import json
import sys


def main():
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} input.ndjson output.txt", file=sys.stderr)
        sys.exit(1)

    in_path = sys.argv[1]
    out_path = sys.argv[2]

    with open(in_path, "r") as f:
        lines = f.readlines()

    out_lines = []

    for line in lines:
        line = line.strip()
        if not line:
            continue

        obj = json.loads(line)

        # Skip metadata
        if "meta" in obj:
            continue

        # Names
        if "in" in obj and "str" in obj:
            s = obj["str"]
            out_lines.append(f"#NS {s['pre']} {s['str']}")
            continue

        if "in" in obj and "num" in obj:
            n = obj["num"]
            out_lines.append(f"#NI {n['pre']} {n['i']}")
            continue

        # Levels
        if "il" in obj:
            if "succ" in obj:
                out_lines.append(f"#US {obj['succ']}")
            elif "max" in obj:
                a, b = obj["max"]
                out_lines.append(f"#UM {a} {b}")
            elif "imax" in obj:
                a, b = obj["imax"]
                out_lines.append(f"#UIM {a} {b}")
            elif "param" in obj:
                out_lines.append(f"#UP {obj['param']}")
            continue

        # Expressions
        if "ie" in obj:
            if "bvar" in obj:
                out_lines.append(f"#EV {obj['bvar']}")
            elif "sort" in obj:
                out_lines.append(f"#ES {obj['sort']}")
            elif "const" in obj:
                c = obj["const"]
                us = " ".join(str(u) for u in c.get("us", []))
                if us:
                    out_lines.append(f"#EC {c['name']} {us}")
                else:
                    out_lines.append(f"#EC {c['name']}")
            elif "app" in obj:
                a = obj["app"]
                out_lines.append(f"#EA {a['fn']} {a['arg']}")
            elif "lam" in obj:
                la = obj["lam"]
                bi = binder_char(la.get("binderInfo", "default"))
                out_lines.append(f"#EL {bi} {la['type']} {la['body']}")
            elif "forallE" in obj:
                fa = obj["forallE"]
                bi = binder_char(fa.get("binderInfo", "default"))
                out_lines.append(f"#EP {bi} {fa['type']} {fa['body']}")
            elif "letE" in obj:
                le = obj["letE"]
                out_lines.append(f"#EZ {le['name']} {le['type']} {le['value']} {le['body']}")
            elif "proj" in obj:
                p = obj["proj"]
                # Projection: encode as #EPROJ (extension)
                out_lines.append(f"#EPROJ {p['typeName']} {p['idx']} {p['struct']}")
            elif "natVal" in obj:
                out_lines.append(f"#EN {obj['natVal']}")
            elif "strVal" in obj:
                out_lines.append(f"#EStr {obj['strVal']}")
            elif "mdata" in obj:
                # mdata wraps an expression, just emit the inner expression index
                out_lines.append(f"#EV {obj['mdata']['expr']}")
            continue

        # Declarations
        if "axiom" in obj:
            ax = obj["axiom"]
            lps = " ".join(str(p) for p in ax.get("levelParams", []))
            if lps:
                out_lines.append(f"#AX {ax['name']} {ax['type']} {lps}")
            else:
                out_lines.append(f"#AX {ax['name']} {ax['type']}")
            continue

        if "def" in obj:
            d = obj["def"]
            lps = " ".join(str(p) for p in d.get("levelParams", []))
            if lps:
                out_lines.append(f"#DEF {d['name']} {d['type']} {d['value']} {lps}")
            else:
                out_lines.append(f"#DEF {d['name']} {d['type']} {d['value']}")
            continue

        if "thm" in obj:
            t = obj["thm"]
            lps = " ".join(str(p) for p in t.get("levelParams", []))
            if lps:
                out_lines.append(f"#DEF {t['name']} {t['type']} {t['value']} {lps}")
            else:
                out_lines.append(f"#DEF {t['name']} {t['type']} {t['value']}")
            continue

        if "opaque" in obj:
            o = obj["opaque"]
            lps = " ".join(str(p) for p in o.get("levelParams", []))
            if lps:
                out_lines.append(f"#DEF {o['name']} {o['type']} {o['value']} {lps}")
            else:
                out_lines.append(f"#DEF {o['name']} {o['type']} {o['value']}")
            continue

        if "quot" in obj:
            out_lines.append("#QUOT")
            continue

        if "inductive" in obj:
            ind = obj["inductive"]
            for ty in ind.get("types", []):
                ctors = ty.get("ctors", [])
                lps = " ".join(str(p) for p in ty.get("levelParams", []))
                ctor_data = ""
                for ci in ctors:
                    for c in ind.get("ctors", []):
                        if c["name"] == ci:
                            nf = c.get("numFields", 0)
                            ctor_data += f" {c['name']} {c['type']} {nf}"
                            break
                line_out = f"#IND {ty.get('numParams', 0)} {ty['name']} {ty['type']} {len(ctors)}{ctor_data}"
                if lps:
                    line_out += f" {lps}"
                out_lines.append(line_out)

            # Emit #REC for each recursor
            for rec in ind.get("recs", []):
                rules = rec.get("rules", [])
                rule_data = ""
                for rule in rules:
                    rule_data += f" {rule['ctor']} {rule['nfields']} {rule['rhs']}"
                np = rec.get("numParams", 0)
                nm = rec.get("numMotives", 1)
                nmin = rec.get("numMinors", 0)
                ni = rec.get("numIndices", 0)
                k = 1 if rec.get("k", False) else 0
                rec_lps = " ".join(str(p) for p in rec.get("levelParams", []))
                line_out = f"#REC {rec['name']} {rec['type']} {np} {nm} {nmin} {ni} {k} {len(rules)}{rule_data}"
                if rec_lps:
                    line_out += f" {rec_lps}"
                out_lines.append(line_out)
            continue

    with open(out_path, "w") as f:
        for line in out_lines:
            f.write(line + "\n")

    print(f"Converted {len(out_lines)} lines to {out_path}", file=sys.stderr)


def binder_char(info):
    if info == "implicit":
        return "#"
    elif info == "strictImplicit":
        return "$"
    elif info == "instImplicit":
        return ")"
    else:
        return "("


if __name__ == "__main__":
    main()

