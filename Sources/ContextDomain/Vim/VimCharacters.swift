import Foundation

/// What kind of character something is, for word motions, and how many
/// columns it takes, for `j` and `k`.
///
/// Both tables were read out of Vim 9.1 with its own `charclass()` and
/// `strdisplaywidth()`, so words break where a Vim user expects them to:
/// letters, punctuation, emoji, kana and kanji are all different words.
/// Each entry is `first code point:value`, and holds until the next entry.
enum VimCharacters {
    /// 0 is blank, 1 punctuation, 2 a letter or digit, 3 an emoji. Higher
    /// numbers are scripts that form words of their own.
    static func kind(_ scalar: UInt32) -> Int {
        if scalar < 0x80 {
            switch scalar {
            case 0x20, 0x09, 0x00: return 0
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: return 2
            default: return 1
            }
        }
        return kinds.value(at: scalar)
    }

    /// Columns on the grid. Tabs depend on the position, so the caller
    /// handles them.
    static func width(_ scalar: UInt32) -> Int {
        if scalar < 0x80 { return scalar < 0x20 || scalar == 0x7F ? 2 : 1 }
        return widths.value(at: scalar)
    }

    private struct Table {
        var starts: [UInt32] = []
        var values: [Int] = []

        init(_ source: String) {
            for entry in source.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == " " }) {
                let parts = entry.split(separator: ":")
                guard parts.count == 2, let start = UInt32(parts[0], radix: 16), let value = Int(parts[1]) else { continue }
                starts.append(start)
                values.append(value)
            }
        }

        func value(at scalar: UInt32) -> Int {
            var low = 0, high = starts.count
            while low < high {
                let middle = (low + high) / 2
                if starts[middle] <= scalar { low = middle + 1 } else { high = middle }
            }
            return low == 0 ? 1 : values[low - 1]
        }
    }

    private static let kinds = Table("""
        80:1, a0:0, a1:1, b5:2, b6:1, c0:2, 37e:1, 37f:2, 387:1, 388:2, 55a:1, 560:2, 589:1, 58a:2, 5be:1,
        5bf:2, 5c0:1, 5c1:2, 5c3:1, 5c4:2, 5f3:1, 5f5:2, 60c:1, 60d:2, 61b:1, 61c:2, 61f:1, 620:2, 66a:1, 66e:2,
        6d4:1, 6d5:2, 700:1, 70e:2, 964:1, 966:2, 970:1, 971:2, df4:1, df5:2, e4f:1, e50:2, e5a:1, e5c:2, f04:1,
        f13:2, f3a:1, f3e:2, f85:1, f86:2, 104a:1, 1050:2, 10fb:1, 10fc:2, 1361:1, 1369:2, 166d:1, 166f:2,
        1680:0, 1681:2, 169b:1, 169d:2, 16eb:1, 16ee:2, 1735:1, 1737:2, 17d4:1, 17dd:2, 1800:1, 180b:2, 2000:0,
        200c:1, 2028:0, 202a:1, 202f:0, 2030:1, 203c:3, 203d:1, 2049:3, 204a:1, 205f:0, 2060:1, 2122:3, 2123:1,
        2139:3, 213a:1, 2194:3, 219a:1, 21a9:3, 21ab:1, 231a:3, 231c:1, 2328:3, 2329:1, 23cf:3, 23d0:1, 23e9:3,
        23f4:1, 23f8:3, 23fb:1, 24c2:3, 24c3:1, 25aa:3, 25ac:1, 25b6:3, 25b7:1, 25c0:3, 25c1:1, 25fb:3, 25ff:1,
        2600:3, 2605:1, 260e:3, 260f:1, 2611:3, 2612:1, 2614:3, 2616:1, 2618:3, 2619:1, 261d:3, 261e:1, 2620:3,
        2621:1, 2622:3, 2624:1, 2626:3, 2627:1, 262a:3, 262b:1, 262e:3, 2630:1, 2638:3, 263b:1, 2640:3, 2641:1,
        2642:3, 2643:1, 2648:3, 2654:1, 265f:3, 2661:1, 2663:3, 2664:1, 2665:3, 2667:1, 2668:3, 2669:1, 267b:3,
        267c:1, 267e:3, 2680:1, 2692:3, 2698:1, 2699:3, 269a:1, 269b:3, 269d:1, 26a0:3, 26a2:1, 26a7:3, 26a8:1,
        26aa:3, 26ac:1, 26b0:3, 26b2:1, 26bd:3, 26bf:1, 26c4:3, 26c6:1, 26c8:3, 26c9:1, 26ce:3, 26d0:1, 26d1:3,
        26d2:1, 26d3:3, 26d5:1, 26e9:3, 26eb:1, 26f0:3, 26f6:1, 26f7:3, 26fb:1, 26fd:3, 26fe:1, 2702:3, 2703:1,
        2705:3, 2706:1, 2708:3, 270e:1, 270f:3, 2710:1, 2712:3, 2713:1, 2714:3, 2715:1, 2716:3, 2717:1, 271d:3,
        271e:1, 2721:3, 2722:1, 2728:3, 2729:1, 2733:3, 2735:1, 2744:3, 2745:1, 2747:3, 2748:1, 274c:3, 274d:1,
        274e:3, 274f:1, 2753:3, 2756:1, 2757:3, 2758:1, 2763:3, 2765:1, 2795:3, 2798:1, 27a1:3, 27a2:1, 27b0:3,
        27b1:1, 27bf:3, 27c0:1, 2800:10240, 2900:1, 2934:3, 2936:1, 2999:2, 29d8:1, 29dc:2, 29fc:1, 29fe:2,
        2b05:3, 2b08:2, 2b1b:3, 2b1d:2, 2b50:3, 2b51:2, 2b55:3, 2b56:2, 2e00:1, 2e80:2, 3000:0, 3001:1, 3021:2,
        3030:3, 3031:2, 303d:3, 303e:2, 3040:12352, 30a0:12448, 3100:2, 3297:3, 3298:2, 3299:3, 329a:2,
        3300:19968, a000:2, ac00:44032, d7a4:2, f900:19968, fb00:2, fd3e:1, fd40:2, fe30:1, fe6c:2, ff00:1,
        ff10:2, ff1a:1, ff21:2, ff3b:1, ff41:2, ff5b:1, ff66:2, 1d000:1, 1d250:2, 1d400:1, 1d800:2, 1f000:1,
        1f004:3, 1f005:1, 1f0cf:3, 1f0d0:1, 1f170:3, 1f172:1, 1f17e:3, 1f180:1, 1f18e:3, 1f18f:1, 1f191:3,
        1f19b:1, 1f1e6:3, 1f200:1, 1f201:3, 1f203:1, 1f21a:3, 1f21b:1, 1f22f:3, 1f230:1, 1f232:3, 1f23b:1,
        1f250:3, 1f252:1, 1f300:3, 1f322:1, 1f324:3, 1f394:1, 1f396:3, 1f398:1, 1f399:3, 1f39c:1, 1f39e:3,
        1f3f1:1, 1f3f3:3, 1f3f6:1, 1f3f7:3, 1f4fe:1, 1f4ff:3, 1f53e:1, 1f549:3, 1f54f:1, 1f550:3, 1f568:1,
        1f56f:3, 1f571:1, 1f573:3, 1f57b:1, 1f587:3, 1f588:1, 1f58a:3, 1f58e:1, 1f590:3, 1f591:1, 1f595:3,
        1f597:1, 1f5a4:3, 1f5a6:1, 1f5a8:3, 1f5a9:1, 1f5b1:3, 1f5b3:1, 1f5bc:3, 1f5bd:1, 1f5c2:3, 1f5c5:1,
        1f5d1:3, 1f5d4:1, 1f5dc:3, 1f5df:1, 1f5e1:3, 1f5e2:1, 1f5e3:3, 1f5e4:1, 1f5e8:3, 1f5e9:1, 1f5ef:3,
        1f5f0:1, 1f5f3:3, 1f5f4:1, 1f5fa:3, 1f650:1, 1f680:3, 1f6c6:1, 1f6cb:3, 1f6d3:1, 1f6d5:3, 1f6d8:1,
        1f6dc:3, 1f6e6:1, 1f6e9:3, 1f6ea:1, 1f6eb:3, 1f6ed:1, 1f6f0:3, 1f6f1:1, 1f6f3:3, 1f6fd:1, 1f7e0:3,
        1f7ec:1, 1f7f0:3, 1f7f1:1, 1f90c:3, 1f93b:1, 1f93c:3, 1f946:1, 1f947:3, 1fa00:2, 1fa70:3, 1fa7d:2,
        1fa80:3, 1fa89:2, 1fa90:3, 1fabe:2, 1fabf:3, 1fac6:2, 1face:3, 1fadc:2, 1fae0:3, 1fae9:2, 1faf0:3,
        1faf9:2, 20000:19968, 2a6e0:2, 2a700:19968, 2b820:2, 2f800:19968, 2fa20:2
        """)

    private static let widths = Table("""
        80:4, a0:1, 70f:6, 710:1, 1100:2, 1160:1, 180b:6, 180f:1, 200b:6, 2010:1, 202a:6, 202f:1, 2060:6,
        2070:1, 231a:2, 231c:1, 2329:2, 232b:1, 23e9:2, 23f4:1, 23f8:2, 23fb:1, 24c2:2, 24c3:1, 25fd:2, 25ff:1,
        2614:2, 2616:1, 261d:2, 261e:1, 2630:2, 2638:1, 2648:2, 2654:1, 267f:2, 2680:1, 268a:2, 2690:1, 2693:2,
        2694:1, 26a1:2, 26a2:1, 26aa:2, 26ac:1, 26bd:2, 26bf:1, 26c4:2, 26c6:1, 26c8:2, 26c9:1, 26ce:2, 26d0:1,
        26d1:2, 26d2:1, 26d3:2, 26d5:1, 26e9:2, 26eb:1, 26f0:2, 26f4:1, 26f5:2, 26f6:1, 26f7:2, 26fb:1, 26fd:2,
        26fe:1, 2705:2, 2706:1, 270a:2, 270e:1, 2728:2, 2729:1, 274c:2, 274d:1, 274e:2, 274f:1, 2753:2, 2756:1,
        2757:2, 2758:1, 2795:2, 2798:1, 27b0:2, 27b1:1, 27bf:2, 27c0:1, 2934:2, 2936:1, 2b1b:2, 2b1d:1, 2b50:2,
        2b51:1, 2b55:2, 2b56:1, 2e80:2, 2e9a:1, 2e9b:2, 2ef4:1, 2f00:2, 2fd6:1, 2ff0:2, 303f:1, 3041:2, 3097:1,
        3099:2, 3100:1, 3105:2, 3130:1, 3131:2, 318f:1, 3190:2, 31e6:1, 31ef:2, 321f:1, 3220:2, 3248:1, 3250:2,
        a48d:1, a490:2, a4c7:1, a960:2, a97d:1, ac00:2, d7a4:1, f900:2, fb00:1, fe10:2, fe1a:1, fe30:2, fe53:1,
        fe54:2, fe67:1, fe68:2, fe6c:1, feff:6, ff00:1, ff01:2, ff61:1, ffe0:2, ffe7:1, fff9:6, fffc:1, fffe:6,
        10000:1, 16fe0:2, 16fe4:1, 16ff0:2, 16ff2:1, 17000:2, 187f8:1, 18800:2, 18cd6:1, 18cff:2, 18d09:1,
        1aff0:2, 1aff4:1, 1aff5:2, 1affc:1, 1affd:2, 1afff:1, 1b000:2, 1b123:1, 1b132:2, 1b133:1, 1b150:2,
        1b153:1, 1b155:2, 1b156:1, 1b164:2, 1b168:1, 1b170:2, 1b2fc:1, 1d300:2, 1d357:1, 1d360:2, 1d377:1,
        1f004:2, 1f005:1, 1f0cf:2, 1f0d0:1, 1f170:2, 1f18a:1, 1f18e:2, 1f18f:1, 1f191:2, 1f19b:1, 1f1e6:2,
        1f203:1, 1f210:2, 1f23c:1, 1f240:2, 1f249:1, 1f250:2, 1f252:1, 1f260:2, 1f266:1, 1f300:2, 1f322:1,
        1f324:2, 1f394:1, 1f396:2, 1f398:1, 1f399:2, 1f39c:1, 1f39e:2, 1f3f1:1, 1f3f3:2, 1f3f6:1, 1f3f7:2,
        1f4fe:1, 1f4ff:2, 1f53e:1, 1f549:2, 1f54f:1, 1f550:2, 1f568:1, 1f56f:2, 1f571:1, 1f573:2, 1f57b:1,
        1f587:2, 1f588:1, 1f58a:2, 1f58e:1, 1f590:2, 1f591:1, 1f595:2, 1f597:1, 1f5a4:2, 1f5a6:1, 1f5a8:2,
        1f5a9:1, 1f5b1:2, 1f5b3:1, 1f5bc:2, 1f5bd:1, 1f5c2:2, 1f5c5:1, 1f5d1:2, 1f5d4:1, 1f5dc:2, 1f5df:1,
        1f5e1:2, 1f5e2:1, 1f5e3:2, 1f5e4:1, 1f5e8:2, 1f5e9:1, 1f5ef:2, 1f5f0:1, 1f5f3:2, 1f5f4:1, 1f5fa:2,
        1f650:1, 1f680:2, 1f6c6:1, 1f6cb:2, 1f6d3:1, 1f6d5:2, 1f6d8:1, 1f6dc:2, 1f6e6:1, 1f6e9:2, 1f6ea:1,
        1f6eb:2, 1f6ed:1, 1f6f0:2, 1f6f1:1, 1f6f3:2, 1f6fd:1, 1f7e0:2, 1f7ec:1, 1f7f0:2, 1f7f1:1, 1f90c:2,
        1f93b:1, 1f93c:2, 1f946:1, 1f947:2, 1fa00:1, 1fa70:2, 1fa7d:1, 1fa80:2, 1fa8a:1, 1fa8f:2, 1fac7:1,
        1face:2, 1fadd:1, 1fadf:2, 1faea:1, 1faf0:2, 1faf9:1, 20000:2, 2fffe:1, 30000:2
        """)
}
