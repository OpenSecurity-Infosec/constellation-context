// Written by `VimFuzz.swift cases`. The results are what Vim 9.1 did; don't
// edit them. Fields: text, keys, result, mode, register. `|` is the cursor,
// `¦` separates commands, `⏎` is a line break, `⇥` a tab. The cases where the
// engine differs from Vim on purpose are left out; see `VimEngine`.
let vimGeneratedCases = #"""
## table
say "he|llo" now	ci"bye<Esc>	say "by|e" now	n	hello¦v
Text⏎⏎```⏎code⏎say "he|llo" now⏎```⏎more⏎	ci"bye<Esc>	Text⏎⏎```⏎code⏎say "by|e" now⏎```⏎more⏎	n	hello¦v
|	ci"bye<Esc>	|	n	¦v
|⏎	ci"bye<Esc>	|⏎	n	⏎¦v
Text⏎say "he|llo" now	ci"bye<Esc>	Text⏎say "by|e" now	n	hello¦v
Text⏎say "he|llo" now⏎	ci"bye<Esc>	Text⏎say "by|e" now⏎	n	hello¦v
😀say "he|llo" now	ci"bye<Esc>	😀say "by|e" now	n	hello¦v
say "he|😀llo" now	ci"bye<Esc>	say "by|e" now	n	he😀llo¦v
say "he|llo" now👍	ci"bye<Esc>	say "by|e" now👍	n	hello¦v
|say "hello" now	ci"bye<Esc>	say "by|e" now	n	hello¦v
Text⏎⏎```⏎code⏎|say "hello" now⏎```⏎more⏎	ci"bye<Esc>	Text⏎⏎```⏎code⏎say "by|e" now⏎```⏎more⏎	n	hello¦v
|	ci"bye<Esc>	|	n	¦v
|⏎	ci"bye<Esc>	|⏎	n	⏎¦v
Text⏎|say "hello" now	ci"bye<Esc>	Text⏎say "by|e" now	n	hello¦v
Text⏎|say "hello" now⏎	ci"bye<Esc>	Text⏎say "by|e" now⏎	n	hello¦v
😀|say "hello" now	ci"bye<Esc>	😀say "by|e" now	n	hello¦v
|😀say "hello" now	ci"bye<Esc>	😀say "by|e" now	n	hello¦v
|say "hello" now👍	ci"bye<Esc>	say "by|e" now👍	n	hello¦v
one t|wo three	daw	one |three	n	two ¦v
Text⏎⏎```⏎code⏎one t|wo three⏎```⏎more⏎	daw	Text⏎⏎```⏎code⏎one |three⏎```⏎more⏎	n	two ¦v
|	daw	|	n	z¦v
|⏎	daw	|	n	⏎⏎¦V
Text⏎one t|wo three	daw	Text⏎one |three	n	two ¦v
Text⏎one t|wo three⏎	daw	Text⏎one |three⏎	n	two ¦v
😀one t|wo three	daw	😀one |three	n	two ¦v
one t|😀wo three	daw	one t|wo three	n	😀¦v
one t|wo three👍	daw	one |three👍	n	two ¦v
f(a, |b)	di(	f(|)	n	a, b¦v
Text⏎⏎```⏎code⏎f(a, |b)⏎```⏎more⏎	di(	Text⏎⏎```⏎code⏎f(|)⏎```⏎more⏎	n	a, b¦v
|	di(	|	n	z¦v
|⏎	di(	|⏎	n	z¦v
Text⏎f(a, |b)	di(	Text⏎f(|)	n	a, b¦v
Text⏎f(a, |b)⏎	di(	Text⏎f(|)⏎	n	a, b¦v
😀f(a, |b)	di(	😀f(|)	n	a, b¦v
f(a, |😀b)	di(	f(|)	n	a, 😀b¦v
f(a, |b)👍	di(	f(|)👍	n	a, b¦v
|one two three four	d3w	|four	n	one two three ¦v
Text⏎⏎```⏎code⏎|one two three four⏎```⏎more⏎	d3w	Text⏎⏎```⏎code⏎|four⏎```⏎more⏎	n	one two three ¦v
|	d3w	|	n	z¦v
|⏎	d3w	|	n	⏎¦V
Text⏎|one two three four	d3w	Text⏎|four	n	one two three ¦v
Text⏎|one two three four⏎	d3w	Text⏎|four⏎	n	one two three ¦v
😀|one two three four	d3w	😀|four	n	one two three ¦v
|😀one two three four	d3w	|three four	n	😀one two ¦v
|one two three four👍	d3w	|four👍	n	one two three ¦v
|one two three	dw¦.	|three	n	two ¦v
Text⏎⏎```⏎code⏎|one two three⏎```⏎more⏎	dw¦.	Text⏎⏎```⏎code⏎|three⏎```⏎more⏎	n	two ¦v
|	dw¦.	|	n	z¦v
|⏎	dw¦.	|	n	⏎¦V
Text⏎|one two three	dw¦.	Text⏎|three	n	two ¦v
Text⏎|one two three⏎	dw¦.	Text⏎|three⏎	n	two ¦v
😀|one two three	dw¦.	😀|three	n	two ¦v
|😀one two three	dw¦.	|two three	n	one ¦v
|one two three👍	dw¦.	|three👍	n	two ¦v
no qu|otes here	ci"x<Esc>	no qu|tes here	n	o¦v
Text⏎⏎```⏎code⏎no qu|otes here⏎```⏎more⏎	ci"x<Esc>	Text⏎⏎```⏎code⏎no qu|tes here⏎```⏎more⏎	n	o¦v
|	ci"x<Esc>	|	n	z¦v
|⏎	ci"x<Esc>	|⏎	n	z¦v
Text⏎no qu|otes here	ci"x<Esc>	Text⏎no qu|tes here	n	o¦v
Text⏎no qu|otes here⏎	ci"x<Esc>	Text⏎no qu|tes here⏎	n	o¦v
😀no qu|otes here	ci"x<Esc>	😀no qu|tes here	n	o¦v
no qu|😀otes here	ci"x<Esc>	no qu|otes here	n	😀¦v
no qu|otes here👍	ci"x<Esc>	no qu|tes here👍	n	o¦v
## move
    \" 😀 WORLD WORLD 👍 z.z⏎WOR|LD (a b) 👍 two⏎⇥	h	    \" 😀 WORLD WORLD 👍 z.z⏎WO|RLD (a b) 👍 two⏎⇥	n	z¦v
 foo_|bar `t u`⏎\" ( Why?⏎[1, [2]]⏎❤️⇥End. 日本 --⇥<p>hi</p>⏎  ' a so.) so.) don't⇥😀	h	 foo|_bar `t u`⏎\" ( Why?⏎[1, [2]]⏎❤️⇥End. 日本 --⇥<p>hi</p>⏎  ' a so.) so.) don't⇥😀	n	z¦v
naïve Stop!End.⇥<i>x y</i> two 日本⏎⇥❤️ Stop! tx S|top! \"⏎a  tx⏎  	j	naïve Stop!End.⇥<i>x y</i> two 日本⏎⇥❤️ Stop! tx Stop! \"⏎a  t|x⏎  	n	z¦v
Stop! ...| z.z Why? WORLDEnd.  ⏎Why?	j	Stop! ... z.z Why? WORLDEnd.  ⏎Why|?	n	z¦v
⇥) \ End.⏎" café <i>x y</i> <p>hi</p> so|.)	k	⇥) \ End|.⏎" café <i>x y</i> <p>hi</p> so.)	n	z¦v
⏎H|ello⏎	k	|⏎Hello⏎	n	z¦v
b two t "⏎`t u` naïve| "q r" \⏎	l	b two t "⏎`t u` naïve |"q r" \⏎	n	z¦v
42|⇥<p>hi</p>  ) a three naïve⏎- "q r" \ f(a, b) ...⇥42 かな⏎so.) b "q r" !? 42 's' ⏎<d>⏎</b>⏎	l	42⇥|<p>hi</p>  ) a three naïve⏎- "q r" \ f(a, b) ...⇥42 かな⏎so.) b "q r" !? 42 's' ⏎<d>⏎</b>⏎	n	z¦v
so.) \" [x] a⏎don't a-b⏎⇥⇥😀 café z.z { c } WORLD "q r"⏎⇥⇥End. <p>|hi</p> [x] 	w	so.) \" [x] a⏎don't a-b⏎⇥⇥😀 café z.z { c } WORLD "q r"⏎⇥⇥End. <p>hi|</p> [x] 	n	z¦v
!?⏎⏎⏎Why?⏎[1, [2]] WORLD ❤️ |été (a b)⏎	w	!?⏎⏎⏎Why?⏎[1, [2]] WORLD ❤️ été |(a b)⏎	n	z¦v
  \ b "q r" é|té" "q r"⏎    "⇥<p>hi</p> ) <i>x y</i> "q r" b⏎  `t u` [1, [2]] 42	b	  \ b "q r" |été" "q r"⏎    "⇥<p>hi</p> ) <i>x y</i> "q r" b⏎  `t u` [1, [2]] 42	n	z¦v
t⇥[x] !? </b> f(a, b)⏎⏎- one 👍 (  ⏎  ⏎z.z⇥<b>⇥WORLD a <p>hi<|/p>⏎	b	t⇥[x] !? </b> f(a, b)⏎⏎- one 👍 (  ⏎  ⏎z.z⇥<b>⇥WORLD a <p>hi|</p>⏎	n	z¦v
\" <i>x y</i> |) かな⏎</b>⏎	e	\" <i>x y</i> ) か|な⏎</b>⏎	n	z¦v
  -- (  😀 so.)⏎\" Hello f(a, b) b⏎<i>x y</|i> '⏎[1, [2]] [1, [2]] (a b)	e	  -- (  😀 so.)⏎\" Hello f(a, b) b⏎<i>x y</i|> '⏎[1, [2]] [1, [2]] (a b)	n	z¦v
⏎⇥<i>x y</i>⏎'s'  a-b 42 <p>|hi</p>⏎... x⏎	ge	⏎⇥<i>x y</i>⏎'s'  a-b 42 <p|>hi</p>⏎... x⏎	n	z¦v
⏎⏎  - \!? "q r"tx| ) <p>hi</p>⏎[x] )	ge	⏎⏎  - \!? "q r"t|x ) <p>hi</p>⏎[x] )	n	z¦v
⇥WORLD ) été ⏎    f|(a, b) <b> café b x ⏎😀 WORLD 👍 42  été⏎⏎	gE	⇥WORLD ) ét|é ⏎    f(a, b) <b> café b x ⏎😀 WORLD 👍 42  été⏎⏎	n	z¦v
{ c } a-b x⏎(a| b)  ⏎	gE	{ c } a-b x⏎(|a b)  ⏎	n	z¦v
f(a, b)⇥<p>hi</p>⏎⏎a ... tx a-b ( WORLD⏎End. café a-b <p>hi</p|> Why?	W	f(a, b)⇥<p>hi</p>⏎⏎a ... tx a-b ( WORLD⏎End. café a-b <p>hi</p> |Why?	n	z¦v
⏎|"q r" 👍⏎...⏎	W	⏎"q |r" 👍⏎...⏎	n	z¦v
  |a <p>hi</p>  ⏎⏎    !?  \" ... { c }\" { c }⏎👍 <p>hi</p> \" [1, [2]]<p>hi</p> 👍⏎	B	|  a <p>hi</p>  ⏎⏎    !?  \" ... { c }\" { c }⏎👍 <p>hi</p> \" [1, [2]]<p>hi</p> 👍⏎	n	z¦v
so.) three " -|-⏎	B	so.) three " |--⏎	n	z¦v
⇥\"| <b>⏎) 👍 😀⇥"tx t⏎	E	⇥\" <b|>⏎) 👍 😀⇥"tx t⏎	n	z¦v
... ( t| ... f(a, b) End.	E	... ( t ..|. f(a, b) End.	n	z¦v
⇥été 's' z.z a⇥WORLD⏎one foo_bar⏎ naïve naïve two 😀 \"⏎"q r" one [x] <p>hi</p> -- ⏎⇥⇥f(a, b) ) (|a-b `t u` 👍	0	⇥été 's' z.z a⇥WORLD⏎one foo_bar⏎ naïve naïve two 😀 \"⏎"q r" one [x] <p>hi</p> -- ⏎|⇥⇥f(a, b) ) (a-b `t u` 👍	n	z¦v
tw|o t " a-b ⏎tx 日本 )  x naïve⏎ End.⇥👍⏎<i>x y</i> tx <b> `t u`	0	|two t " a-b ⏎tx 日本 )  x naïve⏎ End.⇥👍⏎<i>x y</i> tx <b> `t u`	n	z¦v
42 a 42⇥so.)one x⏎été `t u`⏎<p>hi</p> </b>| 's' ' --⏎<i>x y</i>  `t u` x⇥かな⏎	^	42 a 42⇥so.)one x⏎été `t u`⏎|<p>hi</p> </b> 's' ' --⏎<i>x y</i>  `t u` x⇥かな⏎	n	z¦v
⏎⇥[x]⏎`t u` End. a-b| <b> 😀	^	⏎⇥[x]⏎|`t u` End. a-b <b> 😀	n	z¦v
( foo_bar⏎x |t `t u`  Stop! [1, [2]]	$	( foo_bar⏎x t `t u`  Stop! [1, [2]|]	n	z¦v
[1|, [2]]x	$	[1, [2]]|x	n	z¦v
⇥End. '(a b)⏎[x] foo_bar naï|ve\"	g_	⇥End. '(a b)⏎[x] foo_bar naïve\|"	n	z¦v
かな naïve -|-⇥z.z⏎f(a, b) [1, [2]]⏎❤️ <d> b " <i>x y</i> 's'  ⏎⏎(a b) x two a-b⏎	g_	かな naïve --⇥z.|z⏎f(a, b) [1, [2]]⏎❤️ <d> b " <i>x y</i> 's'  ⏎⏎(a b) x two a-b⏎	n	z¦v
  - \"`t u` so.) three |(  ⏎ Stop!⏎⏎[x] \ Stop!⏎  	|	|  - \"`t u` so.) three (  ⏎ Stop!⏎⏎[x] \ Stop!⏎  	n	z¦v
naïve 42 naïve café かな t|hree	|	|naïve 42 naïve café かな three	n	z¦v
" "|q r"⏎threef(a, b) [x] 😀 [1, [2]] a-b⏎don't (  foo_bar --	+	" "q r"⏎|threef(a, b) [x] 😀 [1, [2]] a-b⏎don't (  foo_bar --	n	z¦v
f(a, b) ( <i>x y</i>⇥' ⏎日本 かな 😀 s|o.)⏎	+	f(a, b) ( <i>x y</i>⇥' ⏎日本 かな 😀 so.)⏎|	n	z¦v
`t u` b t <i>x y</i>⏎  f(a, b)⏎two three ) ) 42⇥[1, [|2]]⏎	-	`t u` b t <i>x y</i>⏎  |f(a, b)⏎two three ) ) 42⇥[1, [2]]⏎	n	z¦v
foo_bar '⏎one⏎    <p>hi</p>|...⇥"q r" t 😀	-	foo_bar '⏎|one⏎    <p>hi</p>...⇥"q r" t 😀	n	z¦v
Why? (a b) a-b⇥tWORLD⏎[1, [2]] don|'t⏎`t u` three ) naïve⏎`t u` one  a42 日本	_	Why? (a b) a-b⇥tWORLD⏎|[1, [2]] don't⏎`t u` three ) naïve⏎`t u` one  a42 日本	n	z¦v
⏎日本 | ⏎	_	⏎|日本  ⏎	n	z¦v
naïve été ét|é <d> `t u`⏎	gg	|naïve été été <d> `t u`⏎	n	z¦v
⇥<p>hi</p>⏎<p>hi</p>⏎End.👍 </b>  so.) [1, [|2]]⏎⇥two	gg	⇥|<p>hi</p>⏎<p>hi</p>⏎End.👍 </b>  so.) [1, [2]]⏎⇥two	n	z¦v
⇥⇥|two⏎Why? WORLD⏎x [1, [2]] -- ( naïve	G	⇥⇥two⏎Why? WORLD⏎|x [1, [2]] -- ( naïve	n	z¦v
  x <b>⏎x |' 👍⏎foo_bar  café  a⏎...  t⏎Hello three⇥[1, [2]] WORLD  a	G	  x <b>⏎x ' 👍⏎foo_bar  café  a⏎...  t⏎|Hello three⇥[1, [2]] WORLD  a	n	z¦v
t { c } one"|q r" 👍one⏎	3G	t { c } one"q r" 👍one⏎|	n	z¦v
WORLD⇥... t don't " naï|ve⏎tx⏎End.  <p>hi</p>⏎)  <b> x⏎	3G	WORLD⇥... t don't " naïve⏎tx⏎|End.  <p>hi</p>⏎)  <b> x⏎	n	z¦v
Why?⏎a-b ) |\"⏎	2w	Why?⏎a-b ) \"⏎|	n	z¦v
End. -- z.z </b> 日本 --  ⏎- 😀👍 |" x one  	2w	End. -- z.z </b> 日本 --  ⏎- 😀👍 " x |one  	n	z¦v
  one St|op!  a-b ❤️ one⇥a⏎😀 -- <i>x y</i>⏎[1, [2]] \"⏎two かなEnd. tx <b>	3e	  one Stop!  |a-b ❤️ one⇥a⏎😀 -- <i>x y</i>⏎[1, [2]] \"⏎two かなEnd. tx <b>	n	z¦v
⏎😀⏎日本 <p>hi</p> <b> \ <d> ⏎  - one t|hree ( 日本⏎one { c }⏎	3e	⏎😀⏎日本 <p>hi</p> <b> \ <d> ⏎  - one three ( 日|本⏎one { c }⏎	n	z¦v
⇥... [|x] { c }) <b>  ⏎étéEnd. b⇥Why?⏎three 👍 étéfoo_bar⇥<b> (⏎  cafétx42 a-b foo_bar⏎	2b	⇥|... [x] { c }) <b>  ⏎étéEnd. b⇥Why?⏎three 👍 étéfoo_bar⇥<b> (⏎  cafétx42 a-b foo_bar⏎	n	z¦v
-- </b|>Stop!⏎  - Hello naïve b かな `t u` --⏎(a b) { c } ❤️ `t u` b⏎⏎été a two⏎	2b	-- |</b>Stop!⏎  - Hello naïve b かな `t u` --⏎(a b) { c } ❤️ `t u` b⏎⏎été a two⏎	n	z¦v
⏎  Stop! 's' ... <p>hi</p> End. 👍⏎na|ïve t `t u` a⏎    WORLD so.) txt été café⏎	4l	⏎  Stop! 's' ... <p>hi</p> End. 👍⏎naïve |t `t u` a⏎    WORLD so.) txt été café⏎	n	z¦v
|⇥😀	4l	⇥|😀	n	z¦v
|<d>⏎	2j	<d>⏎|	n	z¦v
⇥⇥t かな Hello</b>|⇥-- --⏎	2j	⇥⇥t かな Hello</b>⇥-- --⏎|	n	z¦v
<d>⇥-- <d> End. 👍⏎⇥⇥WORLD<p>hi</p> 's'⇥naïv|e so.) café⏎ ⏎	2k	<d>⇥-- <d> End. |👍⏎⇥⇥WORLD<p>hi</p> 's'⇥naïve so.) café⏎ ⏎	n	z¦v
(a b) ( Stop!⇥42 End.⏎|⏎42⇥"  ⏎naïve </b>foo_bar [1, [2]]  ⏎`t u`  ... été tx two⏎	2k	|(a b) ( Stop!⇥42 End.⏎⏎42⇥"  ⏎naïve </b>foo_bar [1, [2]]  ⏎`t u`  ... été tx two⏎	n	z¦v
don't three \" [x] ) tx⏎\"</b> ... { c } |<p>hi</p> </b>⏎f(a, b) <p>hi</p> ' !?⇥WORLD⏎( ❤️<i>x y</i> [x] !?⏎	2$	don't three \" [x] ) tx⏎\"</b> ... { c } <p>hi</p> </b>⏎f(a, b) <p>hi</p> ' !?⇥WORL|D⏎( ❤️<i>x y</i> [x] !?⏎	n	z¦v
a so.) { c }f(a, b)⏎⏎' End. Why? かな tx⏎👍 ❤️ |Stop!⏎Why?⏎	2$	a so.) { c }f(a, b)⏎⏎' End. Why? かな tx⏎👍 ❤️ Stop!⏎Why|?⏎	n	z¦v
|</b> ( naïve <i>x y</i> Hello⏎⇥⏎-- Why?⇥b⏎かな	fa	</b> ( n|aïve <i>x y</i> Hello⏎⇥⏎-- Why?⇥b⏎かな	n	z¦v
)⇥End.⇥!?⏎\"|⇥a-bx a-b t  ⏎    [1, [2]] so.) "q r" WORLD  ⏎⏎\" tx	fa	)⇥End.⇥!?⏎\"⇥|a-bx a-b t  ⏎    [1, [2]] so.) "q r" WORLD  ⏎⏎\" tx	n	z¦v
!?⏎⏎ ⏎f(a|, b) ❤️ !? `t u`	Fa	!?⏎⏎ ⏎f(|a, b) ❤️ !? `t u`	n	z¦v
a| <d>⏎z.z	Fa	|a <d>⏎z.z	n	z¦v
⏎three⇥z|.z Hello  "q r"  foo_bar⏎	ta	⏎three⇥z.z Hello  "q r"  foo_|bar⏎	n	z¦v
Hello⇥❤️ "| f(a, b)⏎two⇥❤️ " Stop!⏎été⏎	ta	Hello⇥❤️ " f|(a, b)⏎two⇥❤️ " Stop!⏎été⏎	n	z¦v
foo_bar| { c } Why? かな \ <d>⏎Why?b { c } 's' <d>	Ta	foo_ba|r { c } Why? かな \ <d>⏎Why?b { c } 's' <d>	n	z¦v
foo_bar日本⇥42| "q r" été one⏎ 	Ta	foo_ba|r日本⇥42 "q r" été one⏎ 	n	z¦v
    a-b naïve z.z😀⏎- ) <b> ❤️ End.⏎  ⏎  |  one ' café -- 😀 Hello⏎\⏎	2fo	    a-b naïve z.z😀⏎- ) <b> ❤️ End.⏎  ⏎    one ' café -- 😀 Hell|o⏎\⏎	n	z¦v
\" 's' Stop!⏎⏎z.z <d>⏎❤️ 😀 👍 ..|. foo_bar a-b⏎	2fo	\" 's' Stop!⏎⏎z.z <d>⏎❤️ 😀 👍 ... fo|o_bar a-b⏎	n	z¦v
( naïve a-b⏎" b ... ...⏎z.z [x] 👍⏎ <d> café⏎- ❤️ "q r" <b> foo_bar so.|) foo_bar  	2to	( naïve a-b⏎" b ... ...⏎z.z [x] 👍⏎ <d> café⏎- ❤️ "q r" <b> foo_bar so.) f|oo_bar  	n	z¦v
)  (a b) <i>x y</i> z.z Stop! z.z⏎\⏎    <d> ) Hello  b H|ello⏎    ❤️⇥かな⏎"⏎	fo¦;	)  (a b) <i>x y</i> z.z Stop! z.z⏎\⏎    <d> ) Hello  b Hell|o⏎    ❤️⇥かな⏎"⏎	n	z¦v
⇥⇥café x "q r"⇥foo_bar Why? a ⏎⇥⇥42 's' { c }⏎⇥Stop! f(a, b) two <i>x y</i>⇥(a b)\⏎café ca|fé so.)⏎	fo¦;	⇥⇥café x "q r"⇥foo_bar Why? a ⏎⇥⇥42 's' { c }⏎⇥Stop! f(a, b) two <i>x y</i>⇥(a b)\⏎café café s|o.)⏎	n	z¦v
\  <i>x y</i>⏎End. Hello { c |} "q r" ( ⏎foo_bar 42 so.) { c } [1, [2]] \  ⏎⏎\ "q r"  { c }	fo¦,	\  <i>x y</i>⏎End. Hell|o { c } "q r" ( ⏎foo_bar 42 so.) { c } [1, [2]] \  ⏎⏎\ "q r"  { c }	n	z¦v
tx <b> ... -- Stop! t|wo⏎⏎⏎</b>  ⏎	fo¦,	tx <b> ... -- St|op! two⏎⏎⏎</b>  ⏎	n	z¦v
's' [|x]⇥Stop! don't WORLD x⏎)Stop! --	fo¦2;	's' [x]⇥St|op! don't WORLD x⏎)Stop! --	n	z¦v
été 42 naïve "q r" ...⏎café three <p>hi</|p>⇥Hello  </b>	fo¦2;	été 42 naïve "q r" ...⏎café three <p>hi</p>⇥Hell|o  </b>	n	z¦v
Why? t naïve --⏎😀 f(a, b)⏎|(a b) "q r" Hello⏎  x⏎'s'	}	Why? t naïve --⏎😀 f(a, b)⏎(a b) "q r" Hello⏎  x⏎'s|'	n	z¦v
|Stop! <i>x y</i> 's'⏎	}	Stop! <i>x y</i> 's'⏎|	n	z¦v
⇥⏎  ⏎😀⏎x ( t|wob⇥a-b 	{	|⇥⏎  ⏎😀⏎x ( twob⇥a-b 	n	z¦v
⏎- 👍⏎⏎[1, [2]] かな (a b)⏎⇥t| (	{	⏎- 👍⏎|⏎[1, [2]] かな (a b)⏎⇥t (	n	z¦v
😀 </b> z.z⏎--!?  "q r" ❤️ ⏎two z.z [1, [2]] x )⏎( café <p>hi</p|>\ \"  ⏎	2}	😀 </b> z.z⏎--!?  "q r" ❤️ ⏎two z.z [1, [2]] x )⏎( café <p>hi</p>\ \"  ⏎|	n	z¦v
 \" a-b⇥Hello  Stop! [1, [2]]⏎' ❤️ かなone (⇥so.)⏎) a-b "q r" naïve | ⏎b⏎	2}	 \" a-b⇥Hello  Stop! [1, [2]]⏎' ❤️ かなone (⇥so.)⏎) a-b "q r" naïve  ⏎b⏎|	n	z¦v
  )⏎WORLD naï|ve  ⏎日本 t⇥"q r" été 42 café⏎    t⇥<i>x y</i> t naïve </b>⏎	)	  )⏎WORLD naïve  ⏎日本 t⇥"q r" été 42 café⏎    t⇥<i>x y</i> t naïve </b>⏎|	n	z¦v
<p>hi</p> '  foo_bar b ... "q r"⏎two)⏎⏎... two tw|o Why? ) (a b)⏎ 42 👍 so.) ⏎	)	<p>hi</p> '  foo_bar b ... "q r"⏎two)⏎⏎... two two Why? |) (a b)⏎ 42 👍 so.) ⏎	n	z¦v
!? b .|..⏎two Hello x café foo_bar `t u`	(	!? |b ...⏎two Hello x café foo_bar `t u`	n	z¦v
n|aïve [1, [2]] "q r" End. '⏎    <d>'s' so.) '⏎\	(	|naïve [1, [2]] "q r" End. '⏎    <d>'s' so.) '⏎\	n	z¦v
⇥⇥f(a, b)⏎'  a  `t u`⏎- naïve Stop! z.z a [x] `t u`⏎- <b>⇥'⏎ `t u` ) 's' f(a|, b) <b> 😀	%	⇥⇥f(a, b)⏎'  a  `t u`⏎- naïve Stop! z.z a [x] `t u`⏎- <b>⇥'⏎ `t u` ) 's' f|(a, b) <b> 😀	n	z¦v
a⏎  |  !? (a b) WORLD !? b⏎\"⏎	%	a⏎    !? (a b|) WORLD !? b⏎\"⏎	n	z¦v
WORLD ( a-b <i>x y</i> s|o.)  ⏎Hello⏎!? naïve \⏎<d>  😀 café f(a, b) so.) naïve⏎⏎	50%	WORLD ( a-b <i>x y</i> so.)  ⏎Hello⏎|!? naïve \⏎<d>  😀 café f(a, b) so.) naïve⏎⏎	n	z¦v
⏎⇥three \ !? so.) `t u` x⏎ététx a-b so.) a tx⏎WORLD⇥t one⏎W|hy? don't tx⏎	50%	⏎⇥three \ !? so.) `t u` x⏎|ététx a-b so.) a tx⏎WORLD⇥t one⏎Why? don't tx⏎	n	z¦v
❤️⇥so.) </b>| !? <d>⏎⏎</b> <p>hi</p> a f(a, b) 	H	|❤️⇥so.) </b> !? <d>⏎⏎</b> <p>hi</p> a f(a, b) 	n	z¦v
<i>x y</i> naïve été |z.z a-b	H	|<i>x y</i> naïve été z.z a-b	n	z¦v
⏎|" <p>hi</p> three	M	|⏎" <p>hi</p> three	n	z¦v
[|x]⏎ été  End.⏎	M	[x]⏎ |été  End.⏎	n	z¦v
  ⏎foo_bar x WORLD| t⏎	L	  ⏎foo_bar x WORLD t⏎|	n	z¦v
a-b a-b (a |b)'s' 日本  ⏎Hello [x] !?  ❤️ Stop!  ⏎  	L	a-b a-b (a b)'s' 日本  ⏎Hello [x] !?  ❤️ Stop!  ⏎ | 	n	z¦v
## delete
Hello⇥|'⏎</b> [1, [2]] foo_bar one b [x]	dd	|</b> [1, [2]] foo_bar one b [x]	n	Hello⇥'⏎¦V
tx |don't [1, [2]] </b> <i>x y</i> b⏎`t u` caféso.) z.z End.⏎b -- [x]⏎	dd	|`t u` caféso.) z.z End.⏎b -- [x]⏎	n	tx don't [1, [2]] </b> <i>x y</i> b⏎¦V
" "q r"⇥a-b 42⏎⇥⇥Why? <p>hi</p> ❤️ one⏎don't⏎so.) --⇥one)| café --⏎⏎	2dd	" "q r"⇥a-b 42⏎⇥⇥Why? <p>hi</p> ❤️ one⏎don't⏎|	n	so.) --⇥one) café --⏎⏎¦V
tx <b>| [x] <d>⏎	2dd	|	n	tx <b> [x] <d>⏎⏎¦V
Why?⇥[1, [2]] かな Why? End.⏎-- \" a-b 42 日本 { c| }⏎	dw	Why?⇥[1, [2]] かな Why? End.⏎-- \" a-b 42 日本 { c|}⏎	n	 ¦v
|'⏎{ c } 日本⏎⏎Stop! \"⇥<i>x y</i> 日本⏎	dw	|⏎{ c } 日本⏎⏎Stop! \"⇥<i>x y</i> 日本⏎	n	'¦v
t |' 	d2w	t| 	n	' ¦v
WORLDthree 's'| かな ( café ⏎⇥!? z.z café⏎👍 two⏎t x tx foo_bar⏎Stop!⇥foo_bar "	d2w	WORLDthree 's'|( café ⏎⇥!? z.z café⏎👍 two⏎t x tx foo_bar⏎Stop!⇥foo_bar "	n	 かな ¦v
" [1, [2]] \" Why? "⏎<i>x y</i> f(a, b)  a foo_bar<|/b> naïve	3dw	" [1, [2]] \" Why? "⏎<i>x y</i> f(a, b)  a foo_bar<|naïve	n	/b> ¦v
\" <d> '  t ..|. ⏎- a-b 's' [x]⏎⏎	3dw	\" <d> '  t ..|-b 's' [x]⏎⏎	n	. ⏎- a¦v
'⇥a-b⏎42⏎❤️⇥End.  ⏎café 👍 Why|?'	db	'⇥a-b⏎42⏎❤️⇥End.  ⏎café 👍 |?'	n	Why¦v
two 's' [x] "q r"⏎<b>  [x] f(a, b) tx⏎so.) three⏎End.  ' --  a-b⏎x |`t u` two  )	db	two 's' [x] "q r"⏎<b>  [x] f(a, b) tx⏎so.) three⏎End.  ' --  a-b⏎|`t u` two  )	n	x ¦v
one⏎tx |{ c } Why? "z.z⏎- </b> Why? so.) \" \⏎ -- t⏎[1, [2]] Why?t "q r" two	de	one⏎tx | } Why? "z.z⏎- </b> Why? so.) \" \⏎ -- t⏎[1, [2]] Why?t "q r" two	n	{ c¦v
Why? ) ...⏎-- so.) Why?  three| été⏎tx été Why?⇥<p>hi</p> WORLD⏎	de	Why? ) ...⏎-- so.) Why?  thre|e⏎tx été Why?⇥<p>hi</p> WORLD⏎	n	 été¦v
"q r" | b \⏎Stop! f(a, b)⏎	dge	"q r|b \⏎Stop! f(a, b)⏎	n	"  ¦v
- (a b) ( 👍 日本⏎</b> t|wo⏎f(a, b)⏎	dge	- (a b) ( 👍 日本⏎</b|o⏎f(a, b)⏎	n	> tw¦v
| 	dW	|	n	 ¦v
Hello 👍 !? [1, |[2]] \  ⏎⏎<p>hi</p> two  ⏎!? !? 👍 👍 '⏎	dW	Hello 👍 !? [1, |\  ⏎⏎<p>hi</p> two  ⏎!? !? 👍 👍 '⏎	n	[2]] ¦v
👍 a-b⇥\⇥[x|] 日本⏎	dB	👍 a-b⇥\⇥|] 日本⏎	n	[x¦v
...⇥-- [1, [|2]]⏎	dB	...⇥-- [1, |2]]⏎	n	[¦v
|😀日本 x⏎tx z.z a⏎three t ... café ❤️ !?⏎42 's' z.z 42 a-b⏎	dE	| x⏎tx z.z a⏎three t ... café ❤️ !?⏎42 's' z.z 42 a-b⏎	n	😀日本¦v
⇥👍 か|な⏎one 👍⏎かな t <p>hi</p> t⏎	dE	⇥👍 か| 👍⏎かな t <p>hi</p> t⏎	n	な⏎one¦v
" ' End. x z.z [x]⏎don't Stop! かな été [1, [2]]| { c }	d0	" ' End. x z.z [x]⏎| { c }	n	don't Stop! かな été [1, [2]]¦v
⇥⇥❤️日本 日本| <b> ' \⏎three 's'⏎"q r"⏎	d0	| <b> ' \⏎three 's'⏎"q r"⏎	n	⇥⇥❤️日本 日本¦v
日本 \ 42⏎"q r"⏎  Stop! so.) 4|2⏎	d^	日本 \ 42⏎"q r"⏎  |2⏎	n	Stop! so.) 4¦v
z.z (a b) ... Hello b| <d>⏎  \" { c } three café 😀⏎a-b End. café⏎👍 [1, [2]] ❤️ 👍 ) café⏎	d^	| <d>⏎  \" { c } three café 😀⏎a-b End. café⏎👍 [1, [2]] ❤️ 👍 ) café⏎	n	z.z (a b) ... Hello b¦v
na|ïve ' (a b)⇥{ c } '⏎- )  \ tx"⏎    😀	d$	n|a⏎- )  \ tx"⏎    😀	n	ïve ' (a b)⇥{ c } '¦v
x⇥{ c }  été !?⏎<d|> 日本⏎	d$	x⇥{ c }  été !?⏎<|d⏎	n	> 日本¦v
foo_bar <d>⏎日|本	dgg	|	n	foo_bar <d>⏎日本⏎¦V
  ( | t Why?⇥z.z⇥" "q r"⏎<d> Stop!⏎'so.)⏎	dgg	|<d> Stop!⏎'so.)⏎	n	  (  t Why?⇥z.z⇥" "q r"⏎¦V
naï|ve  	dG	|	n	naïve  ⏎¦V
⇥"q r" `t u` WORLD  )⏎b⏎naïve  f(a, b) ' { c }`t u`⏎\ <b> </b> Hello <|b>⏎	dG	⇥"q r" `t u` WORLD  )⏎b⏎|naïve  f(a, b) ' { c }`t u`	n	\ <b> </b> Hello <b>⏎⏎¦V
café\ <p>hi</p>fo|o_bar⏎three z.z [1, [2]] café⏎⏎⏎so.)	dj	|⏎⏎so.)	n	café\ <p>hi</p>foo_bar⏎three z.z [1, [2]] café⏎¦V
⏎|⏎	dj	|	n	⏎⏎¦V
!? End. `t u` -- \" <b>⏎日本⏎so.)⏎|' 👍 WORLDx x	dk	!? End. `t u` -- \" <b>⏎|日本	n	so.)⏎' 👍 WORLDx x⏎¦V
-- x  café été (⏎<b> z.z two ⏎`t u`⇥👍 (⏎) St|op! three two { c } a⏎❤️	dk	-- x  café été (⏎<b> z.z two ⏎|❤️	n	`t u`⇥👍 (⏎) Stop! three two { c } a⏎¦V
⇥⇥(a b) threefoo_bar </b>⏎ | End. WORLD-- a⏎⏎かな two don't one	d}	⇥⇥(a b) threefoo_bar </b>⏎|⏎かな two don't one	n	  End. WORLD-- a⏎¦V
' z.z ...⏎<p>hi</p> WORLD <i>x y</i|>t ⏎⏎ 	d}	' z.z ...⏎<p>hi</p> WORLD <i>x y</|i⏎⏎ 	n	>t ¦v
 "⇥\|"	d{	|"	n	 "⇥\¦v
<d> Hello [x|]⏎	d{	|]⏎	n	<d> Hello [x¦v
  ⏎Wh|y?⏎z.z <b> café かな 's'a	d)	  ⏎W|h⏎z.z <b> café かな 's'a	n	y?¦v
  - two [1, [2]]⏎⇥`t u`⇥bz.z <b> </b>⏎{ c }| café⏎	d)	  - two [1, [2]]⏎⇥`t u`⇥bz.z <b> </b>⏎{ c |}⏎	n	 café¦v
⇥⇥tx| ❤️⏎	d(	| ❤️⏎	n	⇥⇥tx¦v
</b> End.⏎\ café |"q r" ❤️⏎	d(	</b> End.⏎|"q r" ❤️⏎	n	\ café ¦v
été 👍 </b>⏎日本 z.|z [x] café (  ...⏎z.z { c } f(a, b) "⏎(a b) `t u` x  <i>x y</i> so.)	d%	été 👍 </b>⏎日本 z.| café (  ...⏎z.z { c } f(a, b) "⏎(a b) `t u` x  <i>x y</i> so.)	n	z [x]¦v
⏎    ❤️ !?⇥f(|a, b)naïve foo_bar⏎- !? </b>👍 ( Stop! 's' ⏎<p>hi</p> WORLD❤️ b [x] naïve⏎[1, [2]] [1, [2]] かな	d%	⏎    ❤️ !?⇥f|, b)naïve foo_bar⏎- !? </b>👍 ( Stop! 's' ⏎<p>hi</p> WORLD❤️ b [x] naïve⏎[1, [2]] [1, [2]] かな	n	(a¦v
⏎(a b) don't |\"⏎two⇥z.z ( two one (⏎	dfa	⏎(a b) don't |\"⏎two⇥z.z ( two one (⏎	n	z¦v
⇥⇥z.z t⏎End.t 日本⏎ Hello⏎a-b | <p>hi</p> tx	dFa	⇥⇥z.z t⏎End.t 日本⏎ Hello⏎| <p>hi</p> tx	n	a-b ¦v
⏎- (\"⏎    a <b> don't one⏎End. naïv|e t naïve⏎	dFa	⏎- (\"⏎    a <b> don't one⏎End. n|e t naïve⏎	n	aïv¦v
{ c } <p>hi</p> b `t u` 😀⏎⇥naïve⇥b  ⏎かな |"q r" one 日本 naïve !?⏎	dta	{ c } <p>hi</p> b `t u` 😀⏎⇥naïve⇥b  ⏎かな |aïve !?⏎	n	"q r" one 日本 n¦v
{ c } 's'  three WORLD  ⏎!? (a b|) two 日本 a <b>	dta	{ c } 's'  three WORLD  ⏎!? (a b|a <b>	n	) two 日本 ¦v
\ [1, [2]] [1, [2]] (⏎{ c }...⏎ ⏎naïve café f(a,| b) 👍	dTa	\ [1, [2]] [1, [2]] (⏎{ c }...⏎ ⏎naïve café f(a| b) 👍	n	,¦v
b⏎42 42 ... naïve⏎( " <p>hi</p>  ⏎so.) かな naïve [x] "|q r" a-b	dTa	b⏎42 42 ... naïve⏎( " <p>hi</p>  ⏎so.) かな na|q r" a-b	n	ïve [x] "¦v
⏎  - WOR|LDdon't`t u`😀 so.)	d/o<CR>	⏎  - WOR|on't`t u`😀 so.)	n	LDd¦v
{ c } ... ) Why?⇥Why?⇥--⏎{ |c } "q r"⏎..."  a-b End.⏎</b> f(a, b) caféfoo_bar 日本⏎	d/o<CR>	{ c } ... ) Why?⇥Why?⇥--⏎{ |oo_bar 日本⏎	n	c } "q r"⏎..."  a-b End.⏎</b> f(a, b) caféf¦v
⏎    ' <b> [x]⏎⇥|<i>x y</i> 日本 <b>⏎<p>hi</p> one⏎	d?o<CR>	⏎    ' <b> [x]⏎⇥|one⏎	n	<i>x y</i> 日本 <b>⏎<p>hi</p> ¦v
⏎[1, [2]] été ...⇥"  |[x]⏎⇥naïve t \ two z.z Why? 	d?o<CR>	⏎[1, [2]] été ...⇥"  |o z.z Why? 	n	[x]⏎⇥naïve t \ tw¦v
    Hello ' z.|z⏎⇥⏎  - `t u` "q r" 👍 Why? [x] (⏎f(a, b)⇥Stop!	dvj	    Hello ' z|.⏎⇥⏎  - `t u` "q r" 👍 Why? [x] (⏎f(a, b)⇥Stop!	n	z¦v
⏎été  ⏎"q r" [x|] \" 😀⏎{ c } -- かな[1, [2]]	dvj	⏎été  ⏎"q r" [x| かな[1, [2]]	n	] \" 😀⏎{ c } --¦v
⇥(a b) naïve so.)⏎S|top! \ WORLD ❤️ Hello	dVw	⇥|(a b) naïve so.)	n	Stop! \ WORLD ❤️ Hello⏎¦V
  's' one⏎- naïve⇥two| 's' \ 	dVw	  |'s' one	n	- naïve⇥two 's' \ ⏎¦V
⇥⇥Why|? ... </b> !?⏎	D	⇥⇥Wh|y⏎	n	? ... </b> !?¦v
don't ❤️ かな⇥\tx(⏎</b> 42 <b>  !? 42⏎  - z|.z three  tx b⏎ ⏎👍	D	don't ❤️ かな⇥\tx(⏎</b> 42 <b>  !? 42⏎  - |z⏎ ⏎👍	n	.z three  tx b¦v
<i>x y</i> Why?⇥foo_bar⏎'|s'⏎<p>hi</p> ... -- --⏎	2D	<i>x y</i> Why?⇥foo_bar⏎|'⏎	n	s'⏎<p>hi</p> ... -- --¦v
か|な  日本 three Why? 's'⏎	2D	|か	n	な  日本 three Why? 's'⏎¦v
b <|d>⏎	x	b <|>⏎	n	d¦v
Why? a|-b été  { c } <b>  naïve⏎⇥⇥WORLD x⏎	x	Why? a|b été  { c } <b>  naïve⏎⇥⇥WORLD x⏎	n	-¦v
--⏎|Stop! { c } ... 's' <d>⇥42	3x	--⏎|p! { c } ... 's' <d>⇥42	n	Sto¦v
かな `t u`⏎a f|(a, b)	3x	かな `t u`⏎a f| b)	n	(a,¦v
<p>hi|</p> 42 two	X	<p>h|</p> 42 two	n	i¦v
  - |</b> 日本	X	  -|</b> 日本	n	 ¦v
日本!? |f(a, b) b⇥<p>hi</p>⏎Stop! 👍	2X	日本!|f(a, b) b⇥<p>hi</p>⏎Stop! 👍	n	? ¦v
⏎Why? foo_barStop! 😀|⇥"⏎  naïve (⏎⇥café⏎	2X	⏎Why? foo_barStop!|⇥"⏎  naïve (⏎⇥café⏎	n	 😀¦v
## change
⇥<d> "q r" " <p>hi</p>⏎two été f(a, b) ' don't⏎⇥⏎[x]x \⏎{ |c }⇥'	cwx<Esc>	⇥<d> "q r" " <p>hi</p>⏎two été f(a, b) ' don't⏎⇥⏎[x]x \⏎{ |x }⇥'	n	c¦v
two|  かな Stop!❤️ <p>hi</p> a	cwx<Esc>	two|xかな Stop!❤️ <p>hi</p> a	n	  ¦v
<p>hi</p> x |café z.z ❤️ [1, [2]]⏎	c2wx<Esc>	<p>hi</p> x |x.z ❤️ [1, [2]]⏎	n	café z¦v
😀⏎⏎a "q r"⏎<i>x y</|i> three	c2wx<Esc>	😀⏎⏎a "q r"⏎<i>x y</|x three	n	i>¦v
|<b> x⏎b  !? `t u` <d> naïve⏎	3cwx<Esc>	|x x⏎b  !? `t u` <d> naïve⏎	n	<b>¦v
's' a⇥café Why? <i>x |y</i>⏎tx z.z	3cwx<Esc>	's' a⇥café Why? <i>x |x>⏎tx z.z	n	y</i¦v
  <|/b>⏎"  (a b)⏎x two 日本 été 42 かな⏎⇥⇥x⏎	cWx<Esc>	  <|x⏎"  (a b)⏎x two 日本 été 42 かな⏎⇥⇥x⏎	n	/b>¦v
<p>hi</p> z.z⏎<p>hi</p>⏎⏎|!? 	cWx<Esc>	<p>hi</p> z.z⏎<p>hi</p>⏎⏎|x 	n	!?¦v
⇥⇥Why? )⏎"q r"⇥|[x] 	cbx<Esc>	⇥⇥Why? )⏎"q r|x[x] 	n	"⇥¦v
😀 z.z !? </b>⏎<p>hi</p> \"(⏎bfoo_bar <d> " <b> | z.z	cbx<Esc>	😀 z.z !? </b>⏎<p>hi</p> \"(⏎bfoo_bar <d> " <b|x z.z	n	> ¦v
<p>hi</p>⇥café ) don't naïve⏎42 かな⏎'s' \ 👍 |Why? { c }⏎- Why? 😀⏎⏎	cex<Esc>	<p>hi</p>⇥café ) don't naïve⏎42 かな⏎'s' \ 👍 |x? { c }⏎- Why? 😀⏎⏎	n	Why¦v
👍 a b⏎⇥so.) café so.) かな⏎⏎⏎`t u` été ' two  naï|ve  ⏎	cex<Esc>	👍 a b⏎⇥so.) café so.) かな⏎⏎⏎`t u` été ' two  naï|x  ⏎	n	ve¦v
    \ ❤️ <p>hi</p>⏎⇥... naïve naïve  かな <d>  ⏎⏎naïve 日本 x !?| \⏎) End.⏎	ccx<Esc>	    \ ❤️ <p>hi</p>⏎⇥... naïve naïve  かな <d>  ⏎⏎|x⏎) End.⏎	n	naïve 日本 x !? \⏎¦V
⇥<p>hi</p> --"q r" ) End. '⏎😀z.z  two⏎👍 " Stop! 👍⏎42| z.z f(a, b)⏎"<d> tx's'!? a⏎	ccx<Esc>	⇥<p>hi</p> --"q r" ) End. '⏎😀z.z  two⏎👍 " Stop! 👍⏎|x⏎"<d> tx's'!? a⏎	n	42 z.z f(a, b)⏎¦V
' don't x Stop!⏎tx⏎" \ café End. a⏎Why?|⇥<d> b Hello { c } { c }  ⏎	2ccx<Esc>	' don't x Stop!⏎tx⏎" \ café End. a⏎|x	n	Why?⇥<d> b Hello { c } { c }  ⏎⏎¦V
⇥⇥z.z x <d> 😀  (|a b)⇥f(a, b)⏎( ...⏎{ c } !? foo_bar⏎'	2ccx<Esc>	|x⏎{ c } !? foo_bar⏎'	n	⇥⇥z.z x <d> 😀  (a b)⇥f(a, b)⏎( ...⏎¦V
| 	Cx<Esc>	|x	n	 ¦v
  '⏎one⏎naïve z.z⏎Why? [1, [2]] Why?| ...	Cx<Esc>	  '⏎one⏎naïve z.z⏎Why? [1, [2]] Why?|x	n	 ...¦v
 ⏎[1, [2]] x  \" Hello⏎WO|RLD⏎z.z⇥`t u` "q r" don't Hello "⏎	Sx<Esc>	 ⏎[1, [2]] x  \" Hello⏎|x⏎z.z⇥`t u` "q r" don't Hello "⏎	n	WORLD⏎¦V
⏎<|d>	Sx<Esc>	⏎|x	n	<d>⏎¦V
<i>x y</i> tx かな⏎<i>x y</i> Stop!  's' foo_bar { c } x⏎a-b |(a b) 42 😀 </b>⏎	2Sx<Esc>	<i>x y</i> tx かな⏎<i>x y</i> Stop!  's' foo_bar { c } x⏎|x	n	a-b (a b) 42 😀 </b>⏎⏎¦V
    日本⏎⏎<p>hi</p> été x⇥`t u`⏎... a 😀  `t u` |WORLD tx⏎⇥⇥" 	2Sx<Esc>	    日本⏎⏎<p>hi</p> été x⇥`t u`⏎|x	n	... a 😀  `t u` WORLD tx⏎⇥⇥" ⏎¦V
!? ... t⏎' 😀 { c }⇥) </b>⇥<i>x y<|/i>⏎⇥<i>x y</i>⇥!?	sx<Esc>	!? ... t⏎' 😀 { c }⇥) </b>⇥<i>x y<|xi>⏎⇥<i>x y</i>⇥!?	n	/¦v
Hello <i>x y</i> ⏎[1, [2]]⏎naïve⇥<i|>x y</i>⇥(a b) two b (	sx<Esc>	Hello <i>x y</i> ⏎[1, [2]]⏎naïve⇥<i|xx y</i>⇥(a b) two b (	n	>¦v
 </b> so.) [1, [2]]⏎|- été⏎  - naïve⏎x⏎	3sx<Esc>	 </b> so.) [1, [2]]⏎|xté⏎  - naïve⏎x⏎	n	- é¦v
c|afé	3sx<Esc>	c|x	n	afé¦v
WORLD Why? ... foo_bar⏎|one t a-b  ⏎	c$x<Esc>	WORLD Why? ... foo_bar⏎|x⏎	n	one t a-b  ¦v
日本 so.)⏎foo_barWhy? ( one Why? t⏎so.) été "  |xatwo	c$x<Esc>	日本 so.)⏎foo_barWhy? ( one Why? t⏎so.) été "  |x	n	xatwo¦v
z.z Hello [1, [2]|] 日本 two⏎日本 été  one WORLD ⏎	cjx<Esc>	|x⏎	n	z.z Hello [1, [2]] 日本 two⏎日本 été  one WORLD ⏎¦V
<b> " "q r"⏎42 '⏎⇥<d> </b>⏎<p>hi</p>  👍 naïve  "q r" WORL|D 's'⏎[x] x	cjx<Esc>	<b> " "q r"⏎42 '⏎⇥<d> </b>⏎|x	n	<p>hi</p>  👍 naïve  "q r" WORLD 's'⏎[x] x⏎¦V
⏎a-b⇥)| [x]	c}x<Esc>	⏎a-b⇥)|x	n	 [x]¦v
⇥⇥|--	c}x<Esc>	⇥⇥|x	n	--¦v
`t u` one 's' 😀⇥'s'⏎a <p>hi</p>| ' 👍  ⏎    ...⏎⏎</b> café 👍	cfax<Esc>	`t u` one 's' 😀⇥'s'⏎a <p>hi</p>|' 👍  ⏎    ...⏎⏎</b> café 👍	n	 ¦v
!?⏎⏎⇥⇥( かな `t u`  a| { c }⏎⇥⇥foo_bar 's'⏎	cfax<Esc>	!?⏎⏎⇥⇥( かな `t u`  a|{ c }⏎⇥⇥foo_bar 's'⏎	n	 ¦v
  (a b)⏎  ⏎⇥foo|_bar	c0x<Esc>	  (a b)⏎  ⏎|x_bar	n	⇥foo¦v
{ c| } <d> a-b Hello	c0x<Esc>	|x } <d> a-b Hello	n	{ c¦v
## yank
  ⏎⏎    [1,| [2]] three don't café  ... 's'⏎	yy	  ⏎⏎    [1,| [2]] three don't café  ... 's'⏎	n	    [1, [2]] three don't café  ... 's'⏎¦V
 !|? <d>	2yy	 !|? <d>	n	z¦v
👍⇥"q r"`t u` tx a f(a, b)⏎b <b> { c } café Why?⏎|two foo_bar</b> ❤️⏎Why?	Y	👍⇥"q r"`t u` tx a f(a, b)⏎b <b> { c } café Why?⏎|two foo_bar</b> ❤️⏎Why?	n	two foo_bar</b> ❤️⏎¦V
⇥⇥foo_bar tx ' |{ c }⏎naïve ❤️ naïve⏎	yw	⇥⇥foo_bar tx ' |{ c }⏎naïve ❤️ naïve⏎	n	{ ¦v
t ) </b|>⏎z.z End.	yb	t ) </|b>⏎z.z End.	n	b¦v
b⏎foo_bar👍 😀⏎  - tx⏎'En|d. !? </b> a-b	yb	b⏎foo_bar👍 😀⏎  - tx⏎'|End. !? </b> a-b	n	En¦v
  - " 42 <i>x y</i> 's' 😀⏎foo_bar⏎<p>hi</p> かな 😀 a-b 日本⏎    été a </b> two⏎<i>|x y</i>	y$	  - " 42 <i>x y</i> 's' 😀⏎foo_bar⏎<p>hi</p> かな 😀 a-b 日本⏎    été a </b> two⏎<i>|x y</i>	n	x y</i>¦v
\|" Why? Stop! don't  ⏎  - t [x] so.)x 日本⏎	y0	|\" Why? Stop! don't  ⏎  - t [x] so.)x 日本⏎	n	\¦v
⇥Hello End. ( one⏎- -- End.⏎'s' \</b> <i>x y</i>⏎"q r|" ❤️ Why?	y0	⇥Hello End. ( one⏎- -- End.⏎'s' \</b> <i>x y</i>⏎|"q r" ❤️ Why?	n	"q r¦v
|日本⏎<i>x y</i> 's' b  foo_bar WORLD "⏎'s' xHello	yj	|日本⏎<i>x y</i> 's' b  foo_bar WORLD "⏎'s' xHello	n	日本⏎<i>x y</i> 's' b  foo_bar WORLD "⏎¦V
' three <d>⏎⏎End.⏎<p>hi</p> Stop! Why? <i>x y</i>⏎- かな| ' [1, [2]]  	yk	' three <d>⏎⏎End.⏎<p>hi<|/p> Stop! Why? <i>x y</i>⏎- かな ' [1, [2]]  	n	<p>hi</p> Stop! Why? <i>x y</i>⏎- かな ' [1, [2]]  ⏎¦V
⏎⏎  [x] three⏎  - "q r"⇥t⇥👍 été"q r" tx⏎- café`t u` |foo_bar "q r" [1, [2]] \	yk	⏎⏎  [x] three⏎  - "q r"⇥|t⇥👍 été"q r" tx⏎- café`t u` foo_bar "q r" [1, [2]] \	n	  - "q r"⇥t⇥👍 été"q r" tx⏎- café`t u` foo_bar "q r" [1, [2]] \⏎¦V
(a b) 42 [x]Hello⏎42 `t u` 's' End.| b x	y}	(a b) 42 [x]Hello⏎42 `t u` 's' End.| b x	n	 b x¦v
so|.)	yG	|so.)	n	so.)⏎¦V
(|a b) ...  <b>	yG	|(a b) ...  <b>	n	(a b) ...  <b>⏎¦V
été one⏎|	yiw	été on|e⏎	n	e⏎¦v
"⇥two don't <b>⏎⏎foo_bar 日本\ WORLD "q r" ét|é  ⏎Why?⏎⏎	yiw	"⇥two don't <b>⏎⏎foo_bar 日本\ WORLD "q r" |été  ⏎Why?⏎⏎	n	été¦v
) <p>hi</p> ❤️ |naïve [1, [2]] (⏎so.)"q r" ... ⏎	yip	|) <p>hi</p> ❤️ naïve [1, [2]] (⏎so.)"q r" ... ⏎	n	) <p>hi</p> ❤️ naïve [1, [2]] (⏎so.)"q r" ... ⏎¦V
<p>hi</p> ❤️ foo_bar  👍</b>⏎a tx 42⏎<p>hi<|/p> foo_bar tx don't <d> [x]⏎a-b <d> t⏎tx "q r"	yip	|<p>hi</p> ❤️ foo_bar  👍</b>⏎a tx 42⏎<p>hi</p> foo_bar tx don't <d> [x]⏎a-b <d> t⏎tx "q r"	n	<p>hi</p> ❤️ foo_bar  👍</b>⏎a tx 42⏎<p>hi</p> foo_bar tx don't <d> [x]⏎a-b <d> t⏎tx "q r"⏎¦V
[1, [2]] !?  a⏎⏎[x] foo_bar  so.) </b> ) )⏎  かな W|ORLD 's'  ⏎one	y`a	[1, [2]] !?  a⏎⏎[x] foo_bar  so.) </b> ) )⏎  かな W|ORLD 's'  ⏎one	n	z¦v
## indent
かな⏎|42 été foo_bar⏎Stop! two⏎[x]⇥b (a b) Stop! (⏎	>>	かな⏎  |42 été foo_bar⏎Stop! two⏎[x]⇥b (a b) Stop! (⏎	n	z¦v
foo_bar  Hello (⏎42 's' \..|. (</b> ⏎Why? 42 !? tx⏎	>>	foo_bar  Hello (⏎  |42 's' \... (</b> ⏎Why? 42 !? tx⏎	n	z¦v
  - two⏎- so.) !?⏎⏎    ' ... 's'⏎(a b)End|. --	<lt><lt>	  - two⏎- so.) !?⏎⏎    ' ... 's'⏎|(a b)End. --	n	z¦v
f(a, b)... é|té one⏎f(a, b)⏎	<lt><lt>	|f(a, b)... été one⏎f(a, b)⏎	n	z¦v
aWhy? b かな so.)Stop!⏎\  ⏎  one 42 { |c } [1, [2]]⏎	2>>	aWhy? b かな so.)Stop!⏎\  ⏎    |one 42 { c } [1, [2]]⏎	n	z¦v
)⇥<d> ⏎x f(a, b) | ⏎z.z tx⏎so.) naïve⏎\" 😀 (  [x] ' (a b)	2>>	)⇥<d> ⏎  |x f(a, b)  ⏎  z.z tx⏎so.) naïve⏎\" 😀 (  [x] ' (a b)	n	z¦v
tx⇥|b⏎⇥⇥été かなcafé"q r" 42  	3<lt><lt>	|tx⇥b⏎      été かなcafé"q r" 42  	n	z¦v
  42 [x] \" \ \ three⏎😀 f(a, b)⇥{ c } tx foo_bar !?⏎⇥\|café ...⇥three⏎`t u`⇥don't	3<lt><lt>	  42 [x] \" \ \ three⏎😀 f(a, b)⇥{ c } tx foo_bar !?⏎  |\café ...⇥three⏎`t u`⇥don't	n	z¦v
⇥⇥</b> |WORLD "x (⏎⏎naïve a  Hello  かな  WORLD { c }⏎" 😀 42 \"⏎"q r"<b>⇥😀	>j	          |</b> WORLD "x (⏎⏎naïve a  Hello  かな  WORLD { c }⏎" 😀 42 \"⏎"q r"<b>⇥😀	n	z¦v
<p>hi</p>⏎⏎⇥⇥t été <b>(a b) [x] <d>⏎H|ello x  \⇥<d>⏎	>j	<p>hi</p>⏎⏎⇥⇥t été <b>(a b) [x] <d>⏎  |Hello x  \⇥<d>⏎	n	z¦v
End. <i>x y</i> 😀 ❤️⏎-- [|1, [2]]⏎<i>x y</i> 's'⇥'s'⏎' Why? 👍  's' { c } b	>}	End. <i>x y</i> 😀 ❤️⏎  |-- [1, [2]]⏎  <i>x y</i> 's'⇥'s'⏎  ' Why? 👍  's' { c } b	n	z¦v
!? `t u`  b <|/b>tx⏎⏎⏎x😀⇥a⏎	>}	  |!? `t u`  b </b>tx⏎⏎⏎x😀⇥a⏎	n	z¦v
é|té⏎    日本 \" café⏎{ c } <b> naïve naïve ) \"	>G	  |été⏎      日本 \" café⏎  { c } <b> naïve naïve ) \"	n	z¦v
n|aïve	>G	  |naïve	n	z¦v
- [x]b \one⏎⏎!?⏎été z.z 's'  \"⏎ | 👍 café  ❤️  [x] two	<lt>G	- [x]b \one⏎⏎!?⏎été z.z 's'  \"⏎|👍 café  ❤️  [x] two	n	z¦v
Hello a42⏎- \"👍 f(a, b) "...⏎- 😀 don't |) Why? { c }	<lt>G	Hello a42⏎- \"👍 f(a, b) "...⏎|- 😀 don't ) Why? { c }	n	z¦v
⏎|42⏎) \" \" 日本	>ip	⏎  |42⏎  ) \" \" 日本	n	z¦v
日本 ⏎    naïve |naïve </b> z.z	>ip	  |日本 ⏎      naïve naïve </b> z.z	n	z¦v
## case
 WORLD \" </b>⏎b⏎"q r" End. (👍 café⏎<p>hi</p> |a-b [x] <d> <p>hi</p> </b>⏎... Why?	gUw	 WORLD \" </b>⏎b⏎"q r" End. (👍 café⏎<p>hi</p> |A-b [x] <d> <p>hi</p> </b>⏎... Why?	n	z¦v
Hell|o z.z 42⏎(⏎	gUw	Hell|O z.z 42⏎(⏎	n	z¦v
tx 42 { c }⏎foo_|bar⇥three café⇥foo_bar⏎	guw	tx 42 { c }⏎foo_|bar⇥three café⇥foo_bar⏎	n	z¦v
{ c }  Stop! tx かな かな 😀  ⏎ ⏎Hel|lo 👍 <p>hi</p> ❤️ café⏎WORLD <p>hi</p> a-b \⏎	g~w	{ c }  Stop! tx かな かな 😀  ⏎ ⏎Hel|LO 👍 <p>hi</p> ❤️ café⏎WORLD <p>hi</p> a-b \⏎	n	z¦v
Hel|lo⏎café👍[x] ❤️ z.z⏎⏎two 42 { c }	g~w	Hel|LO⏎café👍[x] ❤️ z.z⏎⏎two 42 { c }	n	z¦v
`t u` |" </b>⏎café かな Hello⏎a⏎    Why?⇥Stop!	gUU	|`T U` " </B>⏎café かな Hello⏎a⏎    Why?⇥Stop!	n	z¦v
- 👍 Why?⇥かな か|な  ⏎  - so.) t End. 👍⏎a </b>  Why? </b>	gUU	|- 👍 WHY?⇥かな かな  ⏎  - so.) t End. 👍⏎a </b>  Why? </b>	n	z¦v
👍  -- été <i>x y</i>⏎|\ " "q r"Why?⏎	guu	👍  -- été <i>x y</i>⏎|\ " "q r"why?⏎	n	z¦v
😀 [1, [2]]⏎\"⏎    été Hello WORLD a f(|a, b) "q r"⏎	guu	😀 [1, [2]]⏎\"⏎    |été hello world a f(a, b) "q r"⏎	n	z¦v
St|op!  tx⏎⏎' ...⇥naïve⏎	g~~	|sTOP!  TX⏎⏎' ...⇥naïve⏎	n	z¦v
<b>⏎tx z.z 's|'[1, [2]]⏎(⏎z.z[x] Hello !? かな⏎	g~~	<b>⏎|TX Z.Z 'S'[1, [2]]⏎(⏎z.z[x] Hello !? かな⏎	n	z¦v
z.z  "|q r"⏎x </b>⏎⏎  ⏎	gUiw	z.z  "|Q r"⏎x </b>⏎⏎  ⏎	n	z¦v
t 42 b⏎    one ' Why? on|e one 😀⏎	gUiw	t 42 b⏎    one ' Why? |ONE one 😀⏎	n	z¦v
⏎a-b⇥<i>x y</i> (a b) \"  [1, [2]]  Why?⏎"<d> don'|t <p>hi</p>⏎été so.) one  ⏎❤️  's' foo_bar⏎	gu$	⏎a-b⇥<i>x y</i> (a b) \"  [1, [2]]  Why?⏎"<d> don'|t <p>hi</p>⏎été so.) one  ⏎❤️  's' foo_bar⏎	n	z¦v
(a b) x(a b)⇥-- Why? \⏎  ⏎WORLD| two	g~e	(a b) x(a b)⇥-- Why? \⏎  ⏎WORLD| TWO	n	z¦v
⏎on|e  --⇥<i>x y</i>⏎	g~e	⏎on|E  --⇥<i>x y</i>⏎	n	z¦v
42| 日本 été⏎	gUj	42| 日本 ÉTÉ⏎	n	z¦v
(a b) \"| café⏎⏎!? <p>hi</p> 42	gUj	(A B) \"| CAFÉ⏎⏎!? <p>hi</p> 42	n	z¦v
`t |u` don't <b>⏎	~	`t U|` don't <b>⏎	n	z¦v
" <p>hi</p> End. b <b>⏎⇥⏎⏎été  "q r"  <d>⏎-- t )| !? <d> café⏎	~	" <p>hi</p> End. b <b>⏎⇥⏎⏎été  "q r"  <d>⏎-- t ) |!? <d> café⏎	n	z¦v
" "q| r" one	4~	" "q R" |one	n	z¦v
" tx⏎⇥Hello foo_b|ar⏎  - 😀 ⏎foo_bar { c } </b>  End.	4~	" tx⏎⇥Hello foo_bA|R⏎  - 😀 ⏎foo_bar { c } </b>  End.	n	z¦v
## object
f(a, b)  b⏎don't⏎4|2⇥42⏎  ⏎	diw	f(a, b)  b⏎don't⏎|⇥42⏎  ⏎	n	42¦v
⇥⇥42Hello 's' ... ⏎⇥b WO|RLD⏎⇥⇥42 naïve⇥café été 	daw	⇥⇥42Hello 's' ... ⏎⇥|b⏎⇥⇥42 naïve⇥café été 	n	 WORLD¦v
日|本 <i>x y</i>	yiw	|日本 <i>x y</i>	n	日本¦v
" "q r"⇥`t u` |two	yaw	" "q r"⇥`t u`| two	n	 two¦v
( 👍 Why?⏎Hello WORL|D Hello⏎	ciwx<Esc>	( 👍 Why?⏎Hello |x Hello⏎	n	WORLD¦v
t été so.) ⏎ ❤️ one [1,| [2]] 👍 ❤️ a-b⏎	cawx<Esc>	t été so.) ⏎ ❤️ one [1,|x2]] 👍 ❤️ a-b⏎	n	 [¦v
txo|ne Why? [1, [2]]⏎	diW	| Why? [1, [2]]⏎	n	txone¦v
  - 👍 😀 s|o.) two )⏎	daW	  - 👍 😀 |two )⏎	n	so.) ¦v
foo_bar'|s'⏎	yiW	|foo_bar's'⏎	n	foo_bar's'¦v
 (a b) 42⇥a⏎⇥f(a, b) `t u` tx three three⏎⏎Hello Stop!⏎f(a, b) 😀 42 [x|] { c } Stop!	yaW	 (a b) 42⇥a⏎⇥f(a, b) `t u` tx three three⏎⏎Hello Stop!⏎f(a, b) 😀 42 |[x] { c } Stop!	n	[x] ¦v
- t `t |u` </b> 's'⏎three WORLD⇥!? End. 😀 Why?⏎⏎( 👍⇥`t u` <b> "q r"⏎-- [x] [1, [2]]⇥a-b⇥<p>hi</p>  b	ciWx<Esc>	- t `t |x </b> 's'⏎three WORLD⇥!? End. 😀 Why?⏎⏎( 👍⇥`t u` <b> "q r"⏎-- [x] [1, [2]]⇥a-b⇥<p>hi</p>  b	n	u`¦v
)⏎(a b)⏎foo_bar tx かな <i>x y</i>⇥[x]⏎<|/b>... <b> tx \"⏎a f(a, b) 42⏎	caWx<Esc>	)⏎(a b)⏎foo_bar tx かな <i>x y</i>⇥[x]⏎|x<b> tx \"⏎a f(a, b) 42⏎	n	</b>... ¦v
Why?⏎W|hy?⇥❤️  </b> `t u`	dis	Why?⏎|⇥❤️  </b> `t u`	n	Why?¦v
⇥t|hree ' (a b)⏎- Why?	das	|	n	⇥three ' (a b)⏎- Why?⏎¦V
\" "q r" { c }⏎"one cafétwo⏎)⇥Why? [1, [2]] three f(a, b) "q r"⏎two \"( </b> <|p>hi</p>⏎	yis	\" "q r" { c }⏎"one cafétwo⏎)⇥Why? |[1, [2]] three f(a, b) "q r"⏎two \"( </b> <p>hi</p>⏎	n	[1, [2]] three f(a, b) "q r"⏎two \"( </b> <p>hi</p>¦v
(a b) 42|  <p>hi</p>⏎⏎⏎42 b three 👍  ⏎	yas	|(a b) 42  <p>hi</p>⏎⏎⏎42 b three 👍  ⏎	n	(a b) 42  <p>hi</p>⏎¦V
z.z \ かな one { c }⏎[x] one tx|⇥'s'⏎	cisx<Esc>	|x⏎	n	z.z \ かな one { c }⏎[x] one tx⇥'s'⏎¦V
tw|o⇥z.z⇥日本 <i>x y</i> café	casx<Esc>	|x	n	two⇥z.z⇥日本 <i>x y</i> café¦v
' '  ⏎x⏎<d> a  <p>hi</p|> かな three ⏎	dip	|	n	' '  ⏎x⏎<d> a  <p>hi</p> かな three ⏎¦V
two| foo_bar <b> "	dap	|	n	two foo_bar <b> "⏎¦V
so.)  café 日本 naïve⏎so.) |\ かな <i>x y</i>⏎	yip	|so.)  café 日本 naïve⏎so.) \ かな <i>x y</i>⏎	n	so.)  café 日本 naïve⏎so.) \ かな <i>x y</i>⏎¦V
<d>⏎</b|>⏎⇥⏎foo_bar !?  ) 	yap	|<d>⏎</b>⏎⇥⏎foo_bar !?  ) 	n	<d>⏎</b>⏎⇥⏎¦V
`t u`⇥<p>hi</p> !? Hello café⏎" <b> aété | one z.z	cipx<Esc>	|x	n	`t u`⇥<p>hi</p> !? Hello café⏎" <b> aété  one z.z⏎¦V
so.) \ |so.) t	capx<Esc>	|x	n	so.) \ so.) t⏎¦V
 ⏎⏎<i>x y</i> </b> \" ( ⏎ { c } two| "q r"⏎"	di"	 ⏎⏎<i>x y</i> </b> \" ( ⏎ { c } two "|"⏎"	n	q r¦v
  - one  café three|"q r"⏎	da"	  - one  café thre|e⏎	n	"q r"¦v
so.) [1, [2]] t -- <b|> foo_bar⏎⇥⏎日本⏎42	yi"	so.) [1, [2]] t -- <b|> foo_bar⏎⇥⏎日本⏎42	n	z¦v
(a b) End. </b>⏎`t u`  <b> naïve xa-b⏎<b> b don't été⇥😀⏎  - foo_bar ) (a b|)⏎two { c }⏎	ya"	(a b) End. </b>⏎`t u`  <b> naïve xa-b⏎<b> b don't été⇥😀⏎  - foo_bar ) (a b|)⏎two { c }⏎	n	z¦v
⏎⏎- \" \|" (a b)⏎	ci"x<Esc>	⏎⏎- \" \| (a b)⏎	n	"¦v
 | 	ca"x<Esc>	| 	n	 ¦v
⏎⏎WOR|LD 's' --⏎日本 's'!? naïve 's'	di'	⏎⏎WORLD '|' --⏎日本 's'!? naïve 's'	n	s¦v
(a b)⏎⏎<i>x y</i>  ⏎End. ) End. <i>x y</i> \" 's|'	da'	(a b)⏎⏎<i>x y</i>  ⏎End. ) End. <i>x y</i> \|"	n	 's'¦v
Stop! \" End. foo_bar 42⏎❤️ z|.z café 's'  "q r" 😀⏎a-b⇥<b>⏎\"WORLD 	yi'	Stop! \" End. foo_bar 42⏎❤️ z.z café '|s'  "q r" 😀⏎a-b⇥<b>⏎\"WORLD 	n	s¦v
'|s'⏎⏎  - so.)	ya'	|'s'⏎⏎  - so.)	n	's'¦v
!? |かな⏎😀 ( !?	ci'x<Esc>	!? |な⏎😀 ( !?	n	か¦v
) |<i>x y</i><b> \  ⏎⏎	ca'x<Esc>	) |i>x y</i><b> \  ⏎⏎	n	<¦v
{ c } Hello⇥\" 'b⏎[1, [2]]|⇥`t u` z.z tx (⇥three⏎  - 👍 's'  " 👍⇥</b>⇥naïve⏎WORLD <b> \ 's' don't😀	di`	{ c } Hello⇥\" 'b⏎[1, [2]]⇥`|` z.z tx (⇥three⏎  - 👍 's'  " 👍⇥</b>⇥naïve⏎WORLD <b> \ 's' don't😀	n	t u¦v
`t u` \" |`t u` naïve )⏎</b>  naïve ... ❤️⇥!? two⏎"q r" { c } ❤️ </b> WORLD⏎	da`	`t u` \" |naïve )⏎</b>  naïve ... ❤️⇥!? two⏎"q r" { c } ❤️ </b> WORLD⏎	n	`t u` ¦v
|⇥❤️ `t u` f(a, b) "q r" </b> 42⏎⇥	yi`	⇥❤️ `|t u` f(a, b) "q r" </b> 42⏎⇥	n	t u¦v
  - a { c }⇥\ \" WORLDb⏎-- Hello |--`t u` \" ⏎	ya`	  - a { c }⇥\ \" WORLDb⏎-- Hello --|`t u` \" ⏎	n	`t u` ¦v
😀| Hello⇥(a b) Why?⏎	ci`x<Esc>	😀|Hello⇥(a b) Why?⏎	n	 ¦v
- `t u` |x three don't (a b)⏎ 	ca`x<Esc>	- `t u` | three don't (a b)⏎ 	n	x¦v
\" (  <i>x y</i> <d>{ c }⏎42 tx 😀  café two <p>hi</p>⏎so.) café </b> WORL|D [1, [2]]⏎one été (a b)⏎    😀 End. tx 😀[1, [2]]  )⏎	di(	\" (  <i>x y</i> <d>{ c }⏎42 tx 😀  café two <p>hi</p>⏎so.) café </b> WORLD [1, [2]]⏎one été (|)⏎    😀 End. tx 😀[1, [2]]  )⏎	n	a b¦v
    { c } \ ...⏎⏎⇥⇥👍 ( [1, [2]] かな <b>  foo_b|ar⏎<p>hi</p> two été⇥Stop! End.(a b)⏎)  かな	da(	    { c } \ ...⏎⏎⇥⇥👍 |  かな	n	( [1, [2]] かな <b>  foo_bar⏎<p>hi</p> two été⇥Stop! End.(a b)⏎)¦v
⏎</b> 's' [1, [2]] ..|.⏎  - WORLD f(a, b)( ( )⏎<d> { c } { c } \⏎	yi(	⏎</b> 's' [1, [2]] ...⏎  - WORLD f(|a, b)( ( )⏎<d> { c } { c } \⏎	n	a, b¦v
👍⇥é|té naïve⏎かな 日本 \⏎⏎⏎a-b f(a, b) かな one⇥'  	ya(	👍⇥été naïve⏎かな 日本 \⏎⏎⏎a-b f|(a, b) かな one⇥'  	n	(a, b)¦v
t (a b) one⏎<d>  's'  👍 )x <p>hi</p> ⏎👍  ' 日本 ❤️⏎  - f(a, |b) </b> Why?	ci(x<Esc>	t (a b) one⏎<d>  's'  👍 )x <p>hi</p> ⏎👍  ' 日本 ❤️⏎  - f(|x) </b> Why?	n	a, b¦v
  "⏎😀 " Why? </b>⏎<b> don't |foo_bar	ca(x<Esc>	  "⏎😀 " Why? </b>⏎<b> don't |oo_bar	n	f¦v
    f(a, b) one b '⏎😀 a-b  do|n't (a b)⇥\"⏎</b> Stop! { c } three tx⏎	di)	    f(a, b) one b '⏎😀 a-b  don't (|)⇥\"⏎</b> Stop! { c } three tx⏎	n	a b¦v
⇥⇥café ... ❤️⏎foo_bart|hree don't かな かな `t u`⏎Stop!⏎two⏎"q r" ... (a b) café three	da)	⇥⇥café ... ❤️⏎foo_barthree don't かな かな `t u`⏎Stop!⏎two⏎"q r" ... | café three	n	(a b)¦v
End. (a |b) かな<b>⏎été ( ((⏎x !?⏎<b> don't "q r"	yi)	End. (|a b) かな<b>⏎été ( ((⏎x !?⏎<b> don't "q r"	n	a b¦v
!? two Why? |t ❤️⏎été⇥日本 <b> " (a b)	ya)	!? two Why? t ❤️⏎été⇥日本 <b> " |(a b)	n	(a b)¦v
" one [x] " \" a-b⏎⇥!?  three z.zété| \"⇥z.z⏎<p>hi</p> '⇥z.z Hello 😀 [1, [2]]⏎	ci)x<Esc>	" one [x] " \" a-b⏎⇥!?  three z.zété|\"⇥z.z⏎<p>hi</p> '⇥z.z Hello 😀 [1, [2]]⏎	n	 ¦v
⏎t|wo	ca)x<Esc>	⏎t|o	n	w¦v
End.⏎⏎<i>x y</i> "q r"End. \"⇥café (a b)⏎⇥|⇥-- (a b)  Why? \"⏎<i>x y</i> x été so.) three 	dib	End.⏎⏎<i>x y</i> "q r"End. \"⇥café (a b)⏎⇥⇥-- (|)  Why? \"⏎<i>x y</i> x été so.) three 	n	a b¦v
|f(a, b)	dab	|f	n	(a, b)¦v
one foo_bar [x] <b> (a b)⏎'s' three<i>x y</i> 日本 { c }⏎⇥日本  ⏎<i>x |y</i> été 😀 かな [1, [2]]⏎(a b) " z.z⏎	yib	one foo_bar [x] <b> (a b)⏎'s' three<i>x y</i> 日本 { c }⏎⇥日本  ⏎<i>x y</i> été 😀 かな [1, [2]]⏎(|a b) " z.z⏎	n	a b¦v
-- z.z ... don't⏎two Why?| two⏎tx⏎End. [x] f(a, b)⏎かな かな { c }) tx a⏎	yab	-- z.z ... don't⏎two Why? two⏎tx⏎End. [x] f|(a, b)⏎かな かな { c }) tx a⏎	n	(a, b)¦v
-| f(a, b) été so.) ) Stop! 日本⏎	cibx<Esc>	- f(|x) été so.) ) Stop! 日本⏎	n	a, b¦v
  ⏎x x t ...  's'⇥42⏎t [x]  z.|z⏎	cabx<Esc>	  ⏎x x t ...  's'⇥42⏎t [x]  z|.⏎	n	z¦v
⇥two W|hy? [1, [2]] z.z WORLD so.)	di[	⇥two Why? [|] z.z WORLD so.)	n	1, [2]¦v
⇥⇥naïve \" (  ⏎naïve| (a b) [x] "q r"	da[	⇥⇥naïve \" (  ⏎naïve (a b) | "q r"	n	[x]¦v
`t u`かな End. ⏎a x z.z Stop! f(a, b)⏎    WORLD "q r"| <d> naïve⇥été ...⏎  42  "q r" 's' \" [1, [2]] 👍⏎	yi[	`t u`かな End. ⏎a x z.z Stop! f(a, b)⏎    WORLD "q r" <d> naïve⇥été ...⏎  42  "q r" 's' \" [|1, [2]] 👍⏎	n	1, [2]¦v
--  ⏎⇥⇥<p>hi<|/p>⇥[1, [2]] b	ya[	--  ⏎⇥⇥<p>hi</p>⇥|[1, [2]] b	n	[1, [2]]¦v
⏎..|.b 😀 naïve⏎	ci[x<Esc>	⏎..|b 😀 naïve⏎	n	.¦v
42 |(a b) [1, [2]] " a-b⏎	ca[x<Esc>	42 (a b) |x " a-b⏎	n	[1, [2]]¦v
👍one Hello -- three WORLD⏎⇥two  (a b) !?|t été⏎tx café [1, [2]]⏎...	di]	👍one Hello -- three WORLD⏎⇥two  (a b) !?t été⏎tx café [|]⏎...	n	1, [2]¦v
|⇥⏎⇥`t u` [x] かな " two 	da]	⇥⏎⇥`t u` | かな " two 	n	[x]¦v
[1, [2]] x⇥`t u` <i>x y</i>⏎three⏎<p>hi</p> 日本 <p>hi</p>⏎<b> Why? 42 |"q r" [1, [2]] two⏎	yi]	[1, [2]] x⇥`t u` <i>x y</i>⏎three⏎<p>hi</p> 日本 <p>hi</p>⏎<b> Why? 42 "q r" [|1, [2]] two⏎	n	1, [2]¦v
foo_bar é|té { c }⏎don't </b> [x] Why? `t u`⏎    a-b⇥<p>hi</p> \"⏎one⏎	ya]	foo_bar été { c }⏎don't </b> |[x] Why? `t u`⏎    a-b⇥<p>hi</p> \"⏎one⏎	n	[x]¦v
f(|a, b)⏎[x] End.  )  \"⏎Hello⏎⏎Hello aHello \	ci]x<Esc>	f(a, b)⏎[|x] End.  )  \"⏎Hello⏎⏎Hello aHello \	n	x¦v
three !? f(a, b) | 	ca]x<Esc>	three !? f(a, b)| 	n	 ¦v
foo_bar  ...naïve `t u` <b>⏎⇥W|hy? ❤️⇥a-b café⏎  one かな don't 日本⏎\" ...  tx  { c }⏎a `t u` 42  	di{	foo_bar  ...naïve `t u` <b>⏎⇥Why? ❤️⇥a-b café⏎  one かな don't 日本⏎\" ...  tx  {|}⏎a `t u` 42  	n	 c ¦v
WORLD |😀 ... Hello ❤️⏎⇥⏎  - three⏎  t \" { c } かな ⏎😀	da{	WORLD 😀 ... Hello ❤️⏎⇥⏎  - three⏎  t \" | かな ⏎😀	n	{ c }¦v
⏎⇥⏎⏎42 👍⏎<i>|x y</i>'s'⇥{ c } x one z.z⏎	yi{	⏎⇥⏎⏎42 👍⏎<i>x y</i>'s'⇥{| c } x one z.z⏎	n	 c ¦v
-| 42 { c } 😀 😀⏎[1, [2]] don't Why?	ya{	- 42 |{ c } 😀 😀⏎[1, [2]] don't Why?	n	{ c }¦v
[x] <p>hi</p> ❤️⏎(a b) " été -- </b> [1, [2]]⏎    { c } \⏎a |t End. Stop! \⏎	ci{x<Esc>	[x] <p>hi</p> ❤️⏎(a b) " été -- </b> [1, [2]]⏎    { c } \⏎a | End. Stop! \⏎	n	t¦v
( --| ⏎	ca{x<Esc>	( -|-⏎	n	 ¦v
|⏎  - 😀 😀 [x]Stop! z.z `t u`⏎{ c }	di}	⏎  - 😀 😀 [x]Stop! z.z `t u`⏎{|}	n	 c ¦v
Stop!⇥Why? \" don't two⏎⏎one Hello|  f(a, b)⏎⏎⇥été⇥(a b) { c } -- WORLD	da}	Stop!⇥Why? \" don't two⏎⏎one Hello  f(a, b)⏎⏎⇥été⇥(a b) | -- WORLD	n	{ c }¦v
WO|RLD ) --⇥<p>hi</p>⏎{ c }⏎</b> 42 "⇥😀 's' t⏎	yi}	WORLD ) --⇥<p>hi</p>⏎{| c }⏎</b> 42 "⇥😀 's' t⏎	n	 c ¦v
) { c }⇥[1, [2]] Stop!⏎été (a b) f(a, b)  <d> 's'⏎<p>hi</p> "q r"  foo_bar <d> ...⏎<b>  End. かな-|-⇥{ c } b⏎⏎	ya}	) { c }⇥[1, [2]] Stop!⏎été (a b) f(a, b)  <d> 's'⏎<p>hi</p> "q r"  foo_bar <d> ...⏎<b>  End. かな--⇥|{ c } b⏎⏎	n	{ c }¦v
naïve  \ "⏎  - 👍End. b  ⏎<b> s|o.)⏎a-b "  👍 ...<b> !?  ⏎	ci}x<Esc>	naïve  \ "⏎  - 👍End. b  ⏎<b> s|.)⏎a-b "  👍 ...<b> !?  ⏎	n	o¦v
  - { c |} two⏎tx⏎	ca}x<Esc>	  - |x two⏎tx⏎	n	{ c }¦v
 !?⇥Stop! </b>| t  { c }	diB	 !?⇥Stop! </b> t  {|}	n	 c ¦v
don't  so.) 's' t café "⏎café ... ) |{ c } one⏎ End. (<b>⏎⏎	daB	don't  so.) 's' t café "⏎café ... ) | one⏎ End. (<b>⏎⏎	n	{ c }¦v
one  so.)⏎|⏎  ⏎ { c } f(a, b) caféHello été⏎	yiB	one  so.)⏎⏎  ⏎ {| c } f(a, b) caféHello été⏎	n	 c ¦v
(a b)⇥WORLD <d> ... x 😀 ⏎... |...t⏎foo_bar 's' <p>hi</p> !? \ [1, [2]]⏎ { c } b one⏎	yaB	(a b)⇥WORLD <d> ... x 😀 ⏎... ...t⏎foo_bar 's' <p>hi</p> !? \ [1, [2]]⏎ |{ c } b one⏎	n	{ c }¦v
\" a-b Why?かな (!?⏎  naïve  <d> <i>x y</i> </b> <i>x y</i> --⏎été two !? one  ⏎👍| 42 so.) don't foo_bar⏎⇥⇥<i>x y</i> \" WORLD⏎	ciBx<Esc>	\" a-b Why?かな (!?⏎  naïve  <d> <i>x y</i> </b> <i>x y</i> --⏎été two !? one  ⏎👍|42 so.) don't foo_bar⏎⇥⇥<i>x y</i> \" WORLD⏎	n	 ¦v
(⏎don't " <i>x y</i>| <d> <b>⏎(a b) !?⏎three	caBx<Esc>	(⏎don't " <i>x y</i>|<d> <b>⏎(a b) !?⏎three	n	 ¦v
⇥<p>hi</p> t |`t u` café End. two ⏎) (a b) " Stop! <b>⏎foo_bar b ...  ⏎`t u` 👍End.⇥tx ❤️[x]⏎x \"⏎	di<lt>	⇥<p>hi</p> t `t u` café End. two ⏎) (a b) " Stop! <|>⏎foo_bar b ...  ⏎`t u` 👍End.⇥tx ❤️[x]⏎x \"⏎	n	b¦v
😀 ❤️ WORLD "|q r"⏎!? <i>x y</i> <b> "q r"⇥)don't⏎👍  ⏎	da<lt>	😀 ❤️ WORLD "q r"⏎!? |x y</i> <b> "q r"⇥)don't⏎👍  ⏎	n	<i>¦v
[1, [2]]⏎(a b)  a-|b one naïve été⏎⇥⇥<p>hi</p>⇥café { c }	yi<lt>	[1, [2]]⏎(a b)  a-b one naïve été⏎⇥⇥<|p>hi</p>⇥café { c }	n	p¦v
Stop!| \"😀 one one⏎Stop!--  [1, [2]]⏎`t u`日本 </b> Stop! f(a, b)⏎f(a, b)⇥Why? a { c }⏎	ya<lt>	Stop! \"😀 one one⏎Stop!--  [1, [2]]⏎`t u`日本 |</b> Stop! f(a, b)⏎f(a, b)⇥Why? a { c }⏎	n	</b>¦v
⏎👍⏎x<p>|hi</p> かな (a b) ❤️ <b>	ci<lt>x<Esc>	⏎👍⏎x<p>hi<|x> かな (a b) ❤️ <b>	n	/p¦v
  - \" 's' Hello  foo_ba|r	ca<lt>x<Esc>	  - \" 's' Hello  foo_b|a	n	r¦v
)⏎    don't 😀 { c } Wh|y? { c } [1, [2]]⏎⏎three 日本 <d> a-b⏎	di>	)⏎    don't 😀 { c } Why? { c } [1, [2]]⏎⏎three 日本 <|> a-b⏎	n	d¦v
</b> x⏎"q r" 日本  WORLD⏎"|Why? Hello⏎<p>hi</p>⏎	da>	</b> x⏎"q r" 日本  WORLD⏎"Why? Hello⏎|hi</p>⏎	n	<p>¦v
WORLD café⏎⇥⇥--⇥"q r"⏎Why?| かな tx 日本 \" t⏎⇥⇥(a b)⏎</b> tx <d> ... one	yi>	WORLD café⏎⇥⇥--⇥"q r"⏎Why? かな tx 日本 \" t⏎⇥⇥(a b)⏎<|/b> tx <d> ... one	n	/b¦v
|  <p>hi</p> </b>⏎ ⏎( a (a b) "  (a b) 	ya>	  |<p>hi</p> </b>⏎ ⏎( a (a b) "  (a b) 	n	<p>¦v
(naïvenaïve x⏎Why? z.z f(a, b) b  <d>  foo_bar⏎  z.z 42|  a-b⏎`t u` <d> [x]⏎Why?⏎	ci>x<Esc>	(naïvenaïve x⏎Why? z.z f(a, b) b  <d>  foo_bar⏎  z.z 42  a-b⏎`t u` <|x> [x]⏎Why?⏎	n	d¦v
<b> -- 42  café 42 (⏎'s'⏎foo_bar⇥" |\"⏎  - </b> かな !? <d> two	ca>x<Esc>	<b> -- 42  café 42 (⏎'s'⏎foo_bar⇥" \"⏎  - |x かな !? <d> two	n	</b>¦v
... <d> <p|>hi</p> ( Hello⏎" { c } café 42	dit	... <d> <p>|</p> ( Hello⏎" { c } café 42	n	hi¦v
... été \" <d> one⇥日本  ⏎(<p>hi|</p>⏎-- --	dat	... été \" <d> one⇥日本  ⏎|(⏎-- --	n	<p>hi</p>¦v
{ c } so.) WORLD |<p>hi</p>  ⏎	yit	{ c } so.) WORLD <p>|hi</p>  ⏎	n	hi¦v
⏎(a b) 'a-b</b> --⏎⇥❤️⇥z.z Stop!⏎  - <p>hi</p> "q r" foo_bar⏎Why? <p>hi|</p>  Hello  "	yat	⏎(a b) 'a-b</b> --⏎⇥❤️⇥z.z Stop!⏎  - <p>hi</p> "q r" foo_bar⏎Why? |<p>hi</p>  Hello  "	n	<p>hi</p>¦v
ca|fé ⏎" WORLD (a b)⏎かな⏎	citx<Esc>	ca|é ⏎" WORLD (a b)⏎かな⏎	n	f¦v
⇥⇥!?  ⏎|\"<p>hi</p> t 日本⏎  - ' b⏎  <d> 's' ...	catx<Esc>	⇥⇥!?  ⏎|"<p>hi</p> t 日本⏎  - ' b⏎  <d> 's' ...	n	\¦v
⇥⇥x</b> "⏎<p>hi|</p>⇥(a b)⏎❤️ \" z.z⇥日本 "q r"	d2iw	⇥⇥x</b> "⏎<p>hi|>⇥(a b)⏎❤️ \" z.z⇥日本 "q r"	n	</p¦v
⏎[1,| [2]]a-b⏎  Stop!x a one WORLD [1, [2]]	d2aw	⏎[1,|]]a-b⏎  Stop!x a one WORLD [1, [2]]	n	 [2¦v
-- 😀 ❤️ { c| }⏎⏎⏎	c2awx<Esc>	-- 😀 ❤️ { c|x⏎	n	 }⏎⏎¦v
End. かな<b> 👍 '⏎Stop! f(a, b) three⇥a-b "q r" b⏎one </b> WORL|D⏎⏎b かな	d2ap	|	n	End. かな<b> 👍 '⏎Stop! f(a, b) three⇥a-b "q r" b⏎one </b> WORLD⏎⏎b かな⏎¦V
😀 z.z (⏎    x 👍 |café⏎	d2i(	😀 z.z (⏎    x 👍 |café⏎	n	z¦v
"q r" <i>x |y</i>⇥<d>  ⏎	2da(	"q r" <i>x |y</i>⇥<d>  ⏎	n	z¦v
## edit
|!?	ix<Esc>	|x!?	n	z¦v
naïve \" b one⏎End. z.z z.z don't⏎'s'Hellofoo_bar⏎'⇥( Hell|o 日本 a-b "q r"⏎two End. '	ix<Esc>	naïve \" b one⏎End. z.z z.z don't⏎'s'Hellofoo_bar⏎'⇥( Hell|xo 日本 a-b "q r"⏎two End. '	n	z¦v
<p>hi|</p> <p>hi</p>⏎日本⏎"q r"⏎⇥⏎a-b don't	3ix<Esc>	<p>hixx|x</p> <p>hi</p>⏎日本⏎"q r"⏎⇥⏎a-b don't	n	z¦v
tx foo_bar  ⏎    a-b <|/b> one⏎ 	3ix<Esc>	tx foo_bar  ⏎    a-b <xx|x/b> one⏎ 	n	z¦v
don't ..|.⏎End.Why?⇥don't t two⏎	ax<Esc>	don't ...|x⏎End.Why?⇥don't t two⏎	n	z¦v
⏎|End. WORLD b⏎	ax<Esc>	⏎E|xnd. WORLD b⏎	n	z¦v
- Stop!⇥f(a, b) ⏎⇥⇥z.z été b b `t u`⏎<p>hi</p>Stop! " <d> (|a b) <i>x y</i>⏎  <i>x y</i> 👍 <d>42 f(a, b)	2ax<Esc>	- Stop!⇥f(a, b) ⏎⇥⇥z.z été b b `t u`⏎<p>hi</p>Stop! " <d> (ax|x b) <i>x y</i>⏎  <i>x y</i> 👍 <d>42 f(a, b)	n	z¦v
Stop! ( |(⏎	2ax<Esc>	Stop! ( (x|x⏎	n	z¦v
⏎|	Ix<Esc>	⏎|x	n	z¦v
z|.z⏎...⏎<p>hi</p>  	Ix<Esc>	|xz.z⏎...⏎<p>hi</p>  	n	z¦v
b⏎\ two 42 \" 😀⏎|	2Ix<Esc>	b⏎\ two 42 \" 😀⏎x|x	n	z¦v
⏎two `t u` a⏎|	2Ix<Esc>	⏎two `t u` a⏎x|x	n	z¦v
two⇥a-|b⏎⏎❤️ <b>( f(a, b)  ⏎👍  <i>x y</i>⏎ \⏎	Ax<Esc>	two⇥a-b|x⏎⏎❤️ <b>( f(a, b)  ⏎👍  <i>x y</i>⏎ \⏎	n	z¦v
f(a, b) ⏎|  ⏎👍 WORLD a	Ax<Esc>	f(a, b) ⏎  |x⏎👍 WORLD a	n	z¦v
⇥{ c } 日本 [1, [2]] <i>x y</i> f(|a, b)	3Ax<Esc>	⇥{ c } 日本 [1, [2]] <i>x y</i> f(a, b)xx|x	n	z¦v
's' WORL|D so.)⏎	3Ax<Esc>	's' WORLD so.)xx|x⏎	n	z¦v
one one caf|é⏎"q r" ) été⏎one⇥so.)	ox<Esc>	one one café⏎|x⏎"q r" ) été⏎one⇥so.)	n	z¦v
    one xかな | so.)⏎ ⏎⇥⇥z.z ❤️ WORLD⏎	ox<Esc>	    one xかな  so.)⏎|x⏎ ⏎⇥⇥z.z ❤️ WORLD⏎	n	z¦v
!?<b> </b>⏎<b> <i>x y</i> two⏎⇥⏎⏎ tx  <p>hi</p>| ' x ... 42	2ox<Esc>	!?<b> </b>⏎<b> <i>x y</i> two⏎⇥⏎⏎ tx  <p>hi</p> ' x ... 42⏎x⏎|x	n	z¦v
⏎    Why?⇥f(a, b) ❤️`t u` don't 👍⏎日本  Stop! café Hello ) <p|>hi</p>⏎café (a b) so.) 😀⏎--	2ox<Esc>	⏎    Why?⇥f(a, b) ❤️`t u` don't 👍⏎日本  Stop! café Hello ) <p>hi</p>⏎x⏎|x⏎café (a b) so.) 😀⏎--	n	z¦v
⇥don't⇥|!? so.) -- { c } ⏎    z.z 42f(a, b) "q r" naïve⏎tx don't (a b) End. naïve  	Ox<Esc>	|x⏎⇥don't⇥!? so.) -- { c } ⏎    z.z 42f(a, b) "q r" naïve⏎tx don't (a b) End. naïve  	n	z¦v
{ c } naïve Why? End. ( 👍⏎a-b⏎ End. 😀 th|ree かな [1, [2]]⏎a-b  so.) t⇥'s'	Ox<Esc>	{ c } naïve Why? End. ( 👍⏎a-b⏎|x⏎ End. 😀 three かな [1, [2]]⏎a-b  so.) t⇥'s'	n	z¦v
a " { c } `t u`⏎WORLDEnd.| ...⏎tx⏎⇥été⏎<b> Why? かな foo_bar ...	2Ox<Esc>	a " { c } `t u`⏎x⏎|x⏎WORLDEnd. ...⏎tx⏎⇥été⏎<b> Why? かな foo_bar ...	n	z¦v
tx three '⏎\" WORLD❤️⏎⇥⏎⇥z.z t|wo f(a, b) "q r" かな ⏎[x]⏎	2Ox<Esc>	tx three '⏎\" WORLD❤️⏎⇥⏎x⏎|x⏎⇥z.z two f(a, b) "q r" かな ⏎[x]⏎	n	z¦v
"q r"Stop!⏎⏎  - )| '  don't42⏎"q r" z.z <i>x y</i> 	gIx<Esc>	"q r"Stop!⏎⏎|x  - ) '  don't42⏎"q r" z.z <i>x y</i> 	n	z¦v
⏎😀... foo_bar End|. \⏎	gIx<Esc>	⏎|x😀... foo_bar End. \⏎	n	z¦v
<p>hi</p> three ( "  👍 café⏎don't <d>t two --⏎  -| </b> (a b) { c } [1, [2]]  ) naïve	rz	<p>hi</p> three ( "  👍 café⏎don't <d>t two --⏎  -|z</b> (a b) { c } [1, [2]]  ) naïve	n	z¦v
{ c } don|'t⇥42 ... z.z <i>x y</i>⏎⇥foo_bar かな⏎⏎one⇥so.) ⏎	rz	{ c } don|zt⇥42 ... z.z <i>x y</i>⏎⇥foo_bar かな⏎⏎one⇥so.) ⏎	n	z¦v
so.)</b> café one 😀 café⏎❤️ Stop! { c }⇥"  42⏎z.z 's' かな "q r"⇥a-b⏎(<i>x y<|/i> 👍 (a b)	3rz	so.)</b> café one 😀 café⏎❤️ Stop! { c }⇥"  42⏎z.z 's' かな "q r"⇥a-b⏎(<i>x y<zz|z 👍 (a b)	n	z¦v
"  " 😀| End. ...	3rz	"  " 😀zz|zd. ...	n	z¦v
x日本 z.z⏎`t u`42 -- 👍 ( </b>⏎a-bso.) [x] (a b)⏎    Why?[x]⏎❤️ <p>|hi</p> -- End.  foo_bar	r<CR>	x日本 z.z⏎`t u`42 -- 👍 ( </b>⏎a-bso.) [x] (a b)⏎    Why?[x]⏎❤️ <p>⏎|i</p> -- End.  foo_bar	n	z¦v
⇥)|  ⏎	r<CR>	⇥)⏎| ⏎	n	z¦v
⇥⇥<b> "q r" '|s' かな  ...⏎\ -- \ Why? 	Rxy<Esc>	⇥⇥<b> "q r" 'x|y かな  ...⏎\ -- \ Why? 	n	z¦v
⏎b  two Why? !? 42 (⏎two three "q |r"⏎!? tx two⏎  😀 foo_bar⏎	Rxy<Esc>	⏎b  two Why? !? 42 (⏎two three "q x|y⏎!? tx two⏎  😀 foo_bar⏎	n	z¦v
<p>hi</p>⏎Why? Stop! [1, [2]] { c }⏎😀  [x]⇥|{ c } '	2Rxy<Esc>	<p>hi</p>⏎Why? Stop! [1, [2]] { c }⏎😀  [x]⇥xyx|y} '	n	z¦v
--⏎St|op! 日本`t u` "q r" foo_bar⏎- [1, [2]]⏎)don't⇥</b> --⏎x Why? <p>hi</p>	2Rxy<Esc>	--⏎Stxyx|y日本`t u` "q r" foo_bar⏎- [1, [2]]⏎)don't⇥</b> --⏎x Why? <p>hi</p>	n	z¦v
don't `t u` so.) \" |[1, [2]]⏎⇥⇥Why? \"⏎Why? don't ... f(a, b)⏎	Rxyz<BS><Esc>	don't `t u` so.) \" x|y, [2]]⏎⇥⇥Why? \"⏎Why? don't ... f(a, b)⏎	n	z¦v
z.z End. 's'⏎  - </b>⇥日本 \"  foo_bar⏎one Stop! "q r"⇥f|(a, b)  's' [x]⏎\" Stop!⇥'s' )⏎<p>hi</p> <b> foo_bar	Rxyz<BS><Esc>	z.z End. 's'⏎  - </b>⇥日本 \"  foo_bar⏎one Stop! "q r"⇥fx|y, b)  's' [x]⏎\" Stop!⇥'s' )⏎<p>hi</p> <b> foo_bar	n	z¦v
|a-b  a⏎naïve a⏎  ⏎" (a b)	ione<CR>two<Esc>	one⏎tw|oa-b  a⏎naïve a⏎  ⏎" (a b)	n	z¦v
x "q r" </b>⏎⏎\" tx Stop|! { c } <p>hi</p> \"⏎  - one 👍⇥one été `t u` End.⏎	ione<CR>two<Esc>	x "q r" </b>⏎⏎\" tx Stopone⏎tw|o! { c } <p>hi</p> \"⏎  - one 👍⇥one été `t u` End.⏎	n	z¦v
⏎"q r"`t u`⇥x  ⏎⇥⏎- WORLD |) [1, [2]]⏎	ix<BS><BS>y<Esc>	⏎"q r"`t u`⇥x  ⏎⇥⏎- WORLD|y) [1, [2]]⏎	n	z¦v
[1, |[2]]  foo_bar <b> don't	ix<BS><BS>y<Esc>	[1,|y[2]]  foo_bar <b> don't	n	z¦v
" <b> End. WOR|LD⏎don't  a-b⏎  - foo_bar ... !?⇥( <d> "q r" ⏎	J	" <b> End. WORLD| don't  a-b⏎  - foo_bar ... !?⇥( <d> "q r" ⏎	n	z¦v
❤️ |t⏎ 日本 a-b	J	❤️ t| 日本 a-b	n	z¦v
|⏎  [x]⏎  	3J	[x|]	n	z¦v
日本 ... three " E|nd.⏎End. b naïve " b⏎\ ❤️⇥) `t u`  ⏎	3J	日本 ... three " End. End. b naïve " b| \ ❤️⇥) `t u`  ⏎	n	z¦v
</b> three (⏎one 42 [x] "q r" ⏎b t|x x three tx 42⏎⏎Hello <d> Why?"q r" Stop! ...⏎	gJ	</b> three (⏎one 42 [x] "q r" ⏎b tx x three tx 4|2⏎Hello <d> Why?"q r" Stop! ...⏎	n	z¦v
two tone| </b> 42⏎	gJ	two tone </b> 4|2	n	z¦v
(| 's' 😀⏎	i日本<Esc>	(日|本 's' 😀⏎	n	z¦v
a-b <p>hi</p>Why?⏎\"  |tx one ⏎⏎-- foo_bar ( 👍 👍 42 ⏎	i日本<Esc>	a-b <p>hi</p>Why?⏎\"  日|本tx one ⏎⏎-- foo_bar ( 👍 👍 42 ⏎	n	z¦v
## put
-- x ( 😀⏎  Why?⏎x <d>  Hello a-b⏎(a| b)  \" ) Why?  f(a, b)⏎Hello so.) z.z f(a, b)⏎	yyp	-- x ( 😀⏎  Why?⏎x <d>  Hello a-b⏎(a b)  \" ) Why?  f(a, b)⏎|(a b)  \" ) Why?  f(a, b)⏎Hello so.) z.z f(a, b)⏎	n	(a b)  \" ) Why?  f(a, b)⏎¦V
x⏎<b> don't <p>hi</p>⏎⇥⇥<i>x y</i> café| café⏎(⇥...\" café b café	yyp	x⏎<b> don't <p>hi</p>⏎⇥⇥<i>x y</i> café café⏎⇥⇥|<i>x y</i> café café⏎(⇥...\" café b café	n	⇥⇥<i>x y</i> café café⏎¦V
|... (a b)tx foo_bar so.)⏎Stop!⏎	yyP	|... (a b)tx foo_bar so.)⏎... (a b)tx foo_bar so.)⏎Stop!⏎	n	... (a b)tx foo_bar so.)⏎¦V
foo_ba|r⇥{ c } 's' <p>hi</p>⏎naïve don't⏎    ) ❤️ " so.) ⏎</b>  	yyP	|foo_bar⇥{ c } 's' <p>hi</p>⏎foo_bar⇥{ c } 's' <p>hi</p>⏎naïve don't⏎    ) ❤️ " so.) ⏎</b>  	n	foo_bar⇥{ c } 's' <p>hi</p>⏎¦V
⏎ét|é	yy3p	⏎été⏎|été⏎été⏎été	n	été⏎¦V
... f(a, b) [1, [2]]⇥日本⏎    don't⏎日本<i>x y</i> ⏎ ét|é⇥42\"  👍 { c }	yy3p	... f(a, b) [1, [2]]⇥日本⏎    don't⏎日本<i>x y</i> ⏎ été⇥42\"  👍 { c }⏎ |été⇥42\"  👍 { c }⏎ été⇥42\"  👍 { c }⏎ été⇥42\"  👍 { c }	n	 été⇥42\"  👍 { c }⏎¦V
⇥⇥[1, [2]] (a b) End. "q r" <d> <i>x y</i>⏎Wh|y? ' one naïve so.)	ywP	⇥⇥[1, [2]] (a b) End. "q r" <d> <i>x y</i>⏎Wh|yy? ' one naïve so.)	n	y¦v
    <d> don't  ⏎⏎⏎<|b> a-b	ywP	    <d> don't  ⏎⏎⏎<|bb> a-b	n	b¦v
⏎) b |)  Why? "q r"	yw2p	⏎) b ))  ) |   Why? "q r"	n	)  ¦v
👍 `t u` <b>⏎  two WORLD c|afé ) ⏎t	yw2p	👍 `t u` <b>⏎  two WORLD caafé afé| fé ) ⏎t	n	afé ¦v
Stop|! ❤️ été -- 42⇥' 	ddp	⏎|Stop! ❤️ été -- 42⇥' 	n	Stop! ❤️ été -- 42⇥' ⏎¦V
|	ddp	⏎|	n	⏎¦V
<b>|❤️❤️ b </b> \⏎⇥⏎a-b End. `t u` ' f(a, b) --	ddP	|<b>❤️❤️ b </b> \⏎⇥⏎a-b End. `t u` ' f(a, b) --	n	<b>❤️❤️ b </b> \⏎¦V
foo_ba|r 42	ddP	|foo_bar 42⏎	n	foo_bar 42⏎¦V
  three 😀 Stop|! ❤️⏎z.z⇥f(a, b) b f(a, b) so.)	dwP	  three 😀 Stop!| ❤️⏎z.z⇥f(a, b) b f(a, b) so.)	n	! ¦v
été ( f(a, b) tx 4|2 )⏎a t⇥t <p>hi</p>  	dwP	été ( f(a, b) tx 42| )⏎a t⇥t <p>hi</p>  	n	2 ¦v
日本 x f(a, b)Hell|o ) b⏎	xp	日本 x f(a, b)Hell |o) b⏎	n	o¦v
⏎|(a b) <p>hi</p>  Stop! "⏎	xp	⏎a|( b) <p>hi</p>  Stop! "⏎	n	(¦v
`t u` WORLD one⏎...  ❤️ two⏎one 👍⏎  |  ... ...	yyjgp	`t u` WORLD one⏎...  ❤️ two⏎one 👍⏎    ... ...⏎|    ... ...	n	    ... ...⏎¦V
|	yyjgp	⏎|	n	⏎¦V
\ 👍 (a b) don'tStop!⏎) one</b> [1, [2]] f(a, b)  "⏎    f(a, b) 42 tx Hello café  z.z⏎<b> Hello café naï|ve tx a-b  	yyjgP	\ 👍 (a b) don'tStop!⏎) one</b> [1, [2]] f(a, b)  "⏎    f(a, b) 42 tx Hello café  z.z⏎<b> Hello café naïve tx a-b  ⏎|<b> Hello café naïve tx a-b  	n	<b> Hello café naïve tx a-b  ⏎¦V
⏎x⏎"q r" <p>hi</p> [1, [2]] Why? |café --	yyjgP	⏎x⏎"q r" <p>hi</p> [1, [2]] Why? café --⏎|"q r" <p>hi</p> [1, [2]] Why? café --	n	"q r" <p>hi</p> [1, [2]] Why? café --⏎¦V
!?  one f(a, b) { c }⏎  three don't </b> )⏎❤️⏎- three Hello tw|ofoo_bar⏎foo_bar été [x] ⏎	"ayw"aP	!?  one f(a, b) { c }⏎  three don't </b> )⏎❤️⏎- three Hello twofoo_ba|rofoo_bar⏎foo_bar été [x] ⏎	n	ofoo_bar¦v
⏎かな on|e z.z don't⏎	"ayw"aP	⏎かな one| e z.z don't⏎	n	e ¦v
"q r" <p>|hi</p> <d>⏎été かなa-b⏎  [1, [2]] z.z  ⏎👍  \\"	"add"ap	été かなa-b⏎|"q r" <p>hi</p> <d>⏎  [1, [2]] z.z  ⏎👍  \\"	n	"q r" <p>hi</p> <d>⏎¦V
⏎<d>| <p>hi</p>⏎f(a, b) three b <i>x y</i>... </b>⏎\"⇥Why? 日本 👍⏎	"add"ap	⏎f(a, b) three b <i>x y</i>... </b>⏎|<d> <p>hi</p>⏎\"⇥Why? 日本 👍⏎	n	<d> <p>hi</p>⏎¦V
かな z.z<b> <d> <d> ⏎foo_b|ar tx ) かな Stop! かな  ⏎' End. </b> "q r"⇥42	"Ayyj"Ayy"ap	かな z.z<b> <d> <d> ⏎foo_bar tx ) かな Stop! かな  ⏎' End. </b> "q r"⇥42⏎|foo_bar tx ) かな Stop! かな  ⏎' End. </b> "q r"⇥42	n	foo_bar tx ) かな Stop! かな  ⏎' End. </b> "q r"⇥42⏎¦V
  b ... "q r" ... [1, [2]] `t| u`⏎⏎x (⏎don't ) <b>⏎{ c } two ( z.z\ !?	"Ayyj"Ayy"ap	  b ... "q r" ... [1, [2]] `t u`⏎⏎  |b ... "q r" ... [1, [2]] `t u`⏎⏎x (⏎don't ) <b>⏎{ c } two ( z.z\ !?	n	  b ... "q r" ... [1, [2]] `t u`⏎⏎¦V
[x] End. [x]⏎(⏎- x tx f(a, b)  WORLD⇥"q r"⏎⏎one |Why? two [1, [2]] \	dwdd"-P	[x] End. [x]⏎(⏎- x tx f(a, b)  WORLD⇥"q r"⏎Wh|y	n	one ? two [1, [2]] \⏎¦V
don't  t⏎    x| don't⏎⏎café (a b) 日本⏎かな⇥<b>	dwdd"-P	don't  t⏎| ⏎café (a b) 日本⏎かな⇥<b>	n	    xdon't⏎¦V
  - b <i>x y</i>| かな naïve End. z.z ⏎    tx 👍⏎⇥⇥one "⇥End. (⏎two !? かな one { c } ...  ⏎⇥⇥`t u`  Why? [x]⇥) 's' ❤️⏎	dddd"2p	⇥⇥one "⇥End. (⏎  |- b <i>x y</i> かな naïve End. z.z ⏎two !? かな one { c } ...  ⏎⇥⇥`t u`  Why? [x]⇥) 's' ❤️⏎	n	    tx 👍⏎¦V
  two [x]⏎Hello⏎( End. z.z "q r"WORLD x⏎f|oo_bar	dddd"2p	  two [x]⏎Hello⏎|foo_bar	n	( End. z.z "q r"WORLD x⏎¦V
## select
z.z z.z a⏎été⇥x| z.z	vld	z.z z.z a⏎été⇥x|.z	n	 z¦v
so.) WORLD⏎WORLD --[1, [2]]  日本⏎⏎⇥⇥-- `t u` St|op! [x] \" `t u`⏎a⇥\ [1, [2]] 's' t tx⏎	vld	so.) WORLD⏎WORLD --[1, [2]]  日本⏎⏎⇥⇥-- `t u` St|! [x] \" `t u`⏎a⇥\ [1, [2]] 's' t tx⏎	n	op¦v
\ { c } End.⏎</b> a-b -- tx⏎  - tw|o ❤️ t かな  42 three⏎❤️ <p>hi</p> don't ... かな f(a, b)⏎	vlld	\ { c } End.⏎</b> a-b -- tx⏎  - tw| t かな  42 three⏎❤️ <p>hi</p> don't ... かな f(a, b)⏎	n	o ❤️¦v
)  WORLD  |f(a, b)⏎( so.) ( z.z	vlld	)  WORLD  |, b)⏎( so.) ( z.z	n	f(a¦v
Hello été <b|>⇥naïve⏎ <d>⏎    x café tx a WORLD  	vwd	Hello été <b|aïve⏎ <d>⏎    x café tx a WORLD  	n	>⇥n¦v
  - foo_bar Why? ❤️ 42 three⏎  - <|d> naïve ) tx été \"⏎👍 three <p>hi</p>⏎b  Hello  ( Stop! --⏎" End. Why? été "<b>	vwd	  - foo_bar Why? ❤️ 42 three⏎  - <| naïve ) tx été \"⏎👍 three <p>hi</p>⏎b  Hello  ( Stop! --⏎" End. Why? été "<b>	n	d>¦v
⏎</b> x \" f(a, b)  ⏎x H|ello	ved	⏎</b> x \" f(a, b)  ⏎x |H	n	ello¦v
</b> 's'⇥{ c } 's' " (⏎ かな  ⏎- Hel|lo !? <b>⏎( three	ved	</b> 's'⇥{ c } 's' " (⏎ かな  ⏎- Hel| !? <b>⏎( three	n	lo¦v
"⏎42)  <d> |foo_bar one  ⏎a-b⇥<d> x⏎⏎" b ❤️⏎	vbd	"⏎42)  <d|oo_bar one  ⏎a-b⇥<d> x⏎⏎" b ❤️⏎	n	> f¦v
<i>x y</i>  don't t <b> [1, [2]] <i>x y</i>⏎Why? .|..⏎⇥⇥t ⏎  - 日本 <p>hi</p> ... \"⏎	vbd	<i>x y</i>  don't t <b> [1, [2]] <i>x y</i>⏎Why? |.⏎⇥⇥t ⏎  - 日本 <p>hi</p> ... \"⏎	n	..¦v
⇥⇥)b⏎ |" 's' tx⏎⏎(a b) three  '  ⏎b été⏎	v$d	⇥⇥)b⏎| ⏎(a b) three  '  ⏎b été⏎	n	" 's' tx⏎¦v
f(a, b)⏎  ⏎naïve { c } th|ree⇥`t u`⇥--⏎[x]⇥x	v$d	f(a, b)⏎  ⏎naïve { c } th|[x]⇥x	n	ree⇥`t u`⇥--⏎¦v
three (a b) <p>hi</p> don't  Hello⏎" a-b ❤️| 👍Why? ⏎Why? Why?⏎👍 \"42 naïve⏎	vjd	three (a b) <p>hi</p> don't  Hello⏎" a-b ❤️|?⏎👍 \"42 naïve⏎	n	 👍Why? ⏎Why? Why¦v
 foo_bar z.z 42 <b>⏎  |  42 two Hello⇥so.) ⏎❤️ ) tx `t u`⏎<d> [1, [2]]  ( ⏎\ 👍 x⏎	vjd	 foo_bar z.z 42 <b>⏎  | tx `t u`⏎<d> [1, [2]]  ( ⏎\ 👍 x⏎	n	  42 two Hello⇥so.) ⏎❤️ )¦v
 b (  foo_bar 42 |one z.z⏎{ c } <b> two 😀⇥two `t u`	vkd	 b (  foo_bar 42 |ne z.z⏎{ c } <b> two 😀⇥two `t u`	n	o¦v
⏎⇥👍 \ [1, [2]] かな⏎⏎👍 </b> <p>hi</p>⏎{ |c }	vkd	⏎⇥👍 \ [1, [2]] かな⏎⏎👍| }	n	 </b> <p>hi</p>⏎{ c¦v
--⏎Why? <b>don't 's' 😀 42⏎|naïve three⇥naïve café⏎⏎don't <p>hi</p> かな f(a, b)"	v0d	--⏎Why? <b>don't 's' 😀 42⏎|aïve three⇥naïve café⏎⏎don't <p>hi</p> かな f(a, b)"	n	n¦v
t|hree 日本⏎	v0d	|ree 日本⏎	n	th¦v
⏎<i>x y</i> b )⏎foo_bar x (a b) |'s'	Vd	⏎|<i>x y</i> b )	n	foo_bar x (a b) 's'⏎¦V
a don|'t so.) one naïve(a b)⏎	Vd	|	n	a don't so.) one naïve(a b)⏎¦V
|⇥日本⏎	Vjd	|	n	⇥日本⏎⏎¦V
[1, [2]] ... 's'⏎😀⏎a 😀 f(a, b)⏎⏎⇥⇥été |❤️\" 42 ❤️	Vjd	[1, [2]] ... 's'⏎😀⏎a 😀 f(a, b)⏎|	n	⇥⇥été ❤️\" 42 ❤️⏎¦V
' |かな⏎	VGd	|	n	' かな⏎⏎¦V
's' f(a, b) foo|_bar⏎42⏎⏎(  かな " tx 日本⏎	VGd	|	n	's' f(a, b) foo_bar⏎42⏎⏎(  かな " tx 日本⏎⏎¦V
t a-|b	vlc-<Esc>	t a-|-	n	b¦v
x 👍⏎' \" [1, [2]|]naïve " End.	vlc-<Esc>	x 👍⏎' \" [1, [2]|-aïve " End.	n	]n¦v
b 's' ❤️⇥(a b)  ⏎x Stop! | naïve 's'	Vjcx<Esc>	b 's' ❤️⇥(a b)  ⏎|x	n	x Stop!  naïve 's'⏎¦V
  ) two " End. one '⏎`t u|` z.z <i>x y</i> かな⇥End.	Vjcx<Esc>	  ) two " End. one '⏎|x	n	`t u` z.z <i>x y</i> かな⇥End.⏎¦V
foo_ba|r⏎`t u` b WORLD	vwy	foo_ba|r⏎`t u` b WORLD	n	r⏎`¦v
f(a, b) été⇥かな ❤️ a-b <p>hi</p>⏎かな  -- !?⇥Hello ❤️ on|e⏎'s' b⇥<i>x y</i> [1, [2]] a [x]	vjy	f(a, b) été⇥かな ❤️ a-b <p>hi</p>⏎かな  -- !?⇥Hello ❤️ on|e⏎'s' b⇥<i>x y</i> [1, [2]] a [x]	n	e⏎'s' b⇥<i>x y</i> [1, ¦v
... { c } so.) </b>⇥|'⇥b⏎⏎	Vy	|... { c } so.) </b>⇥'⇥b⏎⏎	n	... { c } so.) </b>⇥'⇥b⏎¦V
one WORLD⏎  - Hell|o three foo_bar⏎⏎	Vy	one WORLD⏎|  - Hello three foo_bar⏎⏎	n	  - Hello three foo_bar⏎¦V
[1, [2]] WORLD naïv|e don't⏎	viwd	[1, [2]] WORLD | don't⏎	n	naïve¦v
4|2	viwd	|	n	42¦v
foo_bar ' café  's' x (a b)⏎- t \" '  (|  { c } don't⏎	vawd	foo_bar ' café  's' x (a b)⏎- t \" '  (| c } don't⏎	n	  {¦v
⏎{ c } ... ❤️`|t u`  ⏎a-b </b> 42don't `t u` \" ⏎	vawd	⏎{ c } ... ❤️`|u`  ⏎a-b </b> 42don't `t u` \" ⏎	n	t ¦v
foo_bar <d>⏎a s|o.)⏎	vawawd	foo_bar <d>⏎|a⏎	n	 so.)¦v
`t u` t so.) <i>x y</i|> 👍 ❤️⏎{ c } Stop! \"	vawawd	`t u` t so.) <i>x y</i|❤️⏎{ c } Stop! \"	n	> 👍 ¦v
⇥f(a, b)⏎b |foo_bar <d>⏎z.z t⏎Hello z.z \" <i>x y</i> 😀  foo_bar ⏎	viwiwd	⇥f(a, b)⏎b |<d>⏎z.z t⏎Hello z.z \" <i>x y</i> 😀  foo_bar ⏎	n	foo_bar ¦v
⏎ ⏎- [1, [2]] " [1, [2]] ) End.⏎⇥|⇥tx	viwiwd	⏎ ⏎- [1, [2]] " [1, [2]] ) End.⏎|	n	⇥⇥tx¦v
    "  <p>hi</p>été t⏎    { c } (a b) so.) ' x 😀 ⏎</b> café b -- </b>⏎|	vipd	    "  <p>hi</p>été t⏎    { c } (a b) so.) ' x 😀 ⏎|</b> café b -- </b>	n	⏎¦V
- é|té  x \ 😀 日本⏎t WORLD	vipd	|	n	- été  x \ 😀 日本⏎t WORLD⏎¦V
⇥⇥<p>hi</p>⏎tété  two x⏎\ !?⏎- 👍⏎foo_bar WORLD -- z.z</|b>⏎	vi(d	⇥⇥<p>hi</p>⏎tété  two x⏎\ !?⏎- 👍⏎foo_bar WORLD -- z.z</|>⏎	n	b¦v
café f(a, b) 's' ' [1, [2]]⏎⇥⇥WORLD tx <p>hi</p> 😀⇥café⏎foo_bar⏎  -| )	vi(d	café f(a, b) 's' ' [1, [2]]⏎⇥⇥WORLD tx <p>hi</p> 😀⇥café⏎foo_bar⏎  -|)	n	 ¦v
⏎foo_bar <b> \  ⏎Why? " "q r"⏎⇥⇥'s'⇥(a b)<d> 日本 z.z |[x]⏎	va(a(d	⏎foo_bar <b> \  ⏎Why? " "q r"⏎⇥⇥'s'⇥(a b)<d> 日本 z.z |x]⏎	n	[¦v
 )  'tw|o été⏎	va(a(d	 )  'tw| été⏎	n	o¦v
f(a, b) !? -- Hello⏎⇥<i>x y</i> " xso.) <p>hi</p> <b>⏎⏎日本 [x|] a-b `t u`⇥two⏎ WORLD 	vi"d	f(a, b) !? -- Hello⏎⇥<i>x y</i> " xso.) <p>hi</p> <b>⏎⏎日本 [x| a-b `t u`⇥two⏎ WORLD 	n	]¦v
⏎⇥(a b)⇥"q r" |tx⏎⏎⇥t <p>hi</p> <b> "!?⏎👍 `t u` 日本 a --	vi"d	⏎⇥(a b)⇥"q r" |x⏎⏎⇥t <p>hi</p> <b> "!?⏎👍 `t u` 日本 a --	n	t¦v
Why?⏎|⇥WORLD f(a, b)⏎two 日本	vitd	Why?⏎|WORLD f(a, b)⏎two 日本	n	⇥¦v
Hello <p>hi</p>  \ two⏎|⏎	vitd	Hello <p>hi</p>  \ two⏎|	n	⏎¦v
one two⏎    \"  so.)⇥[1, [2]]|  "q r"⏎⏎Why? End. )⏎`t u` { c } <d>⏎	vititd	one two⏎    \"  so.)⇥[1, [2]]| "q r"⏎⏎Why? End. )⏎`t u` { c } <d>⏎	n	 ¦v
\x⏎⇥⇥|f(a, b) (a b) [x]  End. ⏎café !?⏎one 日本⇥WORLDnaïve <p>hi</p>	vititd	\x⏎⇥⇥|(a, b) (a b) [x]  End. ⏎café !?⏎one 日本⇥WORLDnaïve <p>hi</p>	n	f¦v
⇥(⏎don't café End. !? "q r"⏎⇥z.z|⇥"q r" "	vlrx	⇥(⏎don't café End. !? "q r"⏎⇥z.z|xxq r" "	n	z¦v
 `t u` -- tx [|x]	vlrx	 `t u` -- tx [|xx	n	z¦v
{ |c }⇥😀 [x]⏎ three [x]  b⏎!? tx café { c }⇥👍 ...	vjrx	{ |xxxxxxxxx⏎xxxree [x]  b⏎!? tx café { c }⇥👍 ...	n	z¦v
  - Stop! [1, [2]]|  </b>⏎	vjrx	  - Stop! [1, [2]]|xxxxxx⏎	n	z¦v
WORLD t⏎|foo_bar WORLD <p>hi</p> かな ❤️⏎	vlJ	WORLD t⏎foo_bar WORLD <p>hi</p> かな |❤️	n	z¦v
End. WORLD⇥z.z [x] 's' Hello⏎  - three "q r" "⏎one⏎f(a, b) 😀  naïve"q r" two⏎|⏎	vlJ	End. WORLD⇥z.z [x] 's' Hello⏎  - three "q r" "⏎one⏎f(a, b) 😀  naïve"q r" two⏎|	n	z¦v
's'⇥Stop!  End. b ⏎!? so.) t WORLD 日本⏎[x]⇥a-b| --⏎    \"  ⏎	VjJ	's'⇥Stop!  End. b ⏎!? so.) t WORLD 日本⏎[x]⇥a-b --| \"  ⏎	n	z¦v
⇥⇥|one t WORLD[1, [2]]⏎"q r" Why? 日本 [1, [2]] 's'⏎	VjJ	⇥⇥one t WORLD[1, [2]]| "q r" Why? 日本 [1, [2]] 's'⏎	n	z¦v
<b>⇥<i>x y</|i>	vl~	<b>⇥<i>x y</|I>	n	z¦v
foo_ba|r )café  	vl~	foo_ba|R )café  	n	z¦v
--👍⏎été ' '  Why? !? "q r"⏎\ Stop! t⏎⏎so.) "|q r"⏎	vwU	--👍⏎été ' '  Why? !? "q r"⏎\ Stop! t⏎⏎so.) "|Q R"⏎	n	z¦v
⏎Stop! three '|s' 👍 Why?⏎⏎	vwU	⏎Stop! three '|S' 👍 Why?⏎⏎	n	z¦v
<b>⇥End. 👍 ⏎( 👍 |... Why?( !?⏎日本<p>hi</p> <p>hi</p>⏎    two !? ' x z.z \"⏎	vwu	<b>⇥End. 👍 ⏎( 👍 |... why?( !?⏎日本<p>hi</p> <p>hi</p>⏎    two !? ' x z.z \"⏎	n	z¦v
  ' [1, [2]]⏎WORL|D !? !?	vwu	  ' [1, [2]]⏎WORL|d !? !?	n	z¦v
three⏎|WORLD ❤️⏎	V>	three⏎  |WORLD ❤️⏎	n	z¦v
⇥... |été  foo_bar⏎⇥Stop! naïve \  's' <b>⏎[x]⏎⏎	V>	      |... été  foo_bar⏎⇥Stop! naïve \  's' <b>⏎[x]⏎⏎	n	z¦v
a tx 👍 \"  St|op! a-b	Vj>	  |a tx 👍 \"  Stop! a-b	n	z¦v
<p>h|i</p> t " Why? ⏎a-b <p>hi</p> a-b  b  `t u` WORLD⏎	Vj>	  |<p>hi</p> t " Why? ⏎  a-b <p>hi</p> a-b  b  `t u` WORLD⏎	n	z¦v
- ' Why?⇥one⏎End.Why? tx  b⏎He|llo Hello café⏎- café " Hello WORLD WORLD⏎	Vj<lt>	- ' Why?⇥one⏎End.Why? tx  b⏎|Hello Hello café⏎- café " Hello WORLD WORLD⏎	n	z¦v
a <|b> { c }	Vj<lt>	|a <b> { c }	n	z¦v
かな⏎⏎Hello W|hy? "  ⏎	vlp	かな⏎⏎Hello W|z? "  ⏎	n	hy¦v
⇥⇥"q r" (a b)⏎  b so.)| { c } <i>x y</i>  don't  \"⏎Why?⇥café a-b⏎tx naïve foo_bar Why? ❤️⏎	vlp	⇥⇥"q r" (a b)⏎  b so.)|z c } <i>x y</i>  don't  \"⏎Why?⇥café a-b⏎tx naïve foo_bar Why? ❤️⏎	n	 {¦v
--⏎😀⏎⏎<d> 42|  ⏎[x] )⏎	yiwvep	--⏎😀⏎⏎<d> 42 | x] )⏎	n	  ⏎[¦v
(a b)  ⏎!? (a b) 's' ) [1, [2]] 😀⏎'s' 42a-b | café  x z.z	yiwvep	(a b)  ⏎!? (a b) 's' ) [1, [2]] 😀⏎'s' 42a-b |   x z.z	n	  café¦v
txone foo_bar  ⏎<i>x y</i>  -- tx <i>x y</i> z.z |かな⏎😀 <d>⏎t (a b)⇥Hello { c }	yywviwp	txone foo_bar  ⏎<i>x y</i>  -- tx <i>x y</i> z.z かな⏎⏎|<i>x y</i>  -- tx <i>x y</i> z.z かな⏎ <d>⏎t (a b)⇥Hello { c }	n	😀¦v
⏎\z.z <b> </b>  so.) かな⏎|"q r" 's' <d> Stop! z.z ⏎	yywviwp	⏎\z.z <b> </b>  so.) かな⏎"⏎|"q r" 's' <d> Stop! z.z ⏎ r" 's' <d> Stop! z.z ⏎	n	q¦v
|don't 42	yiwVp	|don	n	don't 42⏎¦V
WORLD⏎!? ⏎f(a, b) <b>⏎a-b' naïve </b> 😀 f(a, |b)⏎	yiwVp	WORLD⏎!? ⏎f(a, b) <b>⏎|b⏎	n	a-b' naïve </b> 😀 f(a, b)⏎¦V
x \" 日本⏎ ) !? ... two  )\⏎one  b <d>👍⏎  </b> [x] t|hree⏎WORLD ❤️ 's'⏎	vlohd	x \" 日本⏎ ) !? ... two  )\⏎one  b <d>👍⏎  </b> [x] |ee⏎WORLD ❤️ 's'⏎	n	thr¦v
<i>x y</i> " " <b> 😀 b ⏎<|d>	vlohd	<i>x y</i> " " <b> 😀 b ⏎|	n	<d>¦v
⏎x かな かな </|b>⇥👍⏎<i>x y</i> Why?	vjod	⏎x かな かな <|/	n	b>⇥👍⏎<i>x y</i> Why?¦v
b👍 naïve thre|e⏎	vjod	b👍 naïve thr|e	n	e⏎¦v
`t u` café </b> so.)⏎⏎⇥⇥-- so.) </b|> (a b)⏎⏎👍  \ ...⇥b	vlS-<Esc>	`t u` café </b> so.)⏎⏎|-⏎⏎👍  \ ...⇥b	n	⇥⇥-- so.) </b> (a b)⏎¦V
naïve ... { c } foo_ba|r日本 Hello	vlS-<Esc>	|-	n	naïve ... { c } foo_bar日本 Hello⏎¦V
"4|2 naïve⏎日本 one⇥three⏎café z.z⏎<p>hi</p> ) `t u` café "q r"x	vlC-<Esc>	|-⏎日本 one⇥three⏎café z.z⏎<p>hi</p> ) `t u` café "q r"x	n	"42 naïve⏎¦V
|Why? x a⏎a⏎	vlC-<Esc>	|-⏎a⏎	n	Why? x a⏎¦V
WORLD naïve End.⇥<i>x y|</i> [1, [2]] `t u`⏎⏎"q r"	vlD	|⏎"q r"	n	WORLD naïve End.⇥<i>x y</i> [1, [2]] `t u`⏎¦V
|日本	vlD	|	n	日本⏎¦V
⏎⏎<b> " t|  <b>⏎	vlX	⏎⏎|	n	<b> " t  <b>⏎¦V
⇥⏎End.  !? ( \ foo_bar  ⏎    かな naïve </b> x ⏎  ... -- x⏎  42 { c }  [x] two⏎|	vlX	⇥⏎End.  !? ( \ foo_bar  ⏎    かな naïve </b> x ⏎  ... -- x⏎  |42 { c }  [x] two	n	⏎¦V
Why? x so.)été | (⏎z.z⏎so.) <d> z.z)⏎	vjY	|Why? x so.)été  (⏎z.z⏎so.) <d> z.z)⏎	n	Why? x so.)été  (⏎z.z⏎¦V
[1, [2]]W|ORLD  (a b)⏎⏎b  `t u` (⏎tx two <i>x y</i>⏎	vjY	|[1, [2]]WORLD  (a b)⏎⏎b  `t u` (⏎tx two <i>x y</i>⏎	n	[1, [2]]WORLD  (a b)⏎⏎¦V
</b>⏎  - tx [1, [2]] \"⏎ tx </b> naï|ve b  	vwA-<Esc>	</b>⏎  - tx [1, [2]] \"⏎ tx </b> naïve b|-  	n	z¦v
    -- (⏎naïv|e café don't	vwA-<Esc>	    -- (⏎naïve c|-afé don't	n	z¦v
⇥a-b foo_bar⏎Why? one⏎foo_bar <i>x y</i> <b> x z.z⏎</b> </b> d|on't  a⏎	vwI-<Esc>	⇥a-b foo_bar⏎Why? one⏎foo_bar <i>x y</i> <b> x z.z⏎|-</b> </b> don't  a⏎	n	z¦v
foo_bar café Why?⏎|⇥⇥Why?	vwI-<Esc>	foo_bar café Why?⏎|-⇥⇥Why?	n	z¦v
z.z⏎|⏎	vlR-<Esc>	z.z⏎|-⏎	n	⏎¦V
|	vlR-<Esc>	|-	n	⏎¦V
⇥⇥<i>x y</i> --⏎\ (a b) '⏎⏎... 😀 [1, [2]] b --c|afé⏎don't⏎	vV<Esc>	⇥⇥<i>x y</i> --⏎\ (a b) '⏎⏎... 😀 [1, [2]] b --c|afé⏎don't⏎	n	z¦v
`t u` 's'⇥<i>x y</i>  b 😀⏎42 " )⏎<d>  z.z 42 日本été⏎  </b|> 👍 [x] 👍⏎a 😀 👍 two z.z⏎	vl<Esc>gvd	`t u` 's'⇥<i>x y</i>  b 😀⏎42 " )⏎<d>  z.z 42 日本été⏎  </b|👍 [x] 👍⏎a 😀 👍 two z.z⏎	n	> ¦v
one <b>|  😀 f(a, b) 😀 three⏎Hello WORLD	vl<Esc>gvd	one <b>|😀 f(a, b) 😀 three⏎Hello WORLD	n	  ¦v
⇥⏎foo_bar ⏎[x]t \ 👍⏎|three	Vj<Esc>jgvd	⇥⏎foo_bar ⏎|[x]t \ 👍	n	three⏎¦V
    <b> [x] 's' (⏎' ) 's' Hello [|x]⏎three⏎ ⏎  z.z	Vj<Esc>jgvd	    <b> [x] 's' (⏎| ⏎  z.z	n	' ) 's' Hello [x]⏎three⏎¦V
's' <d> 👍⇥z.z⏎été t 日本⇥WORLD "  x⏎- Why? b f(|a, b)	v3ld	's' <d> 👍⇥z.z⏎été t 日本⇥WORLD "  x⏎- Why? b f(|)	n	a, b¦v
  😀 one⏎one three 😀 <d> f(a, b)⏎⏎|one  日本 three été	v3ld	  😀 one⏎one three 😀 <d> f(a, b)⏎⏎| 日本 three été	n	one ¦v
  - かな [x]⏎don't two |👍⏎... (	2vd	  - かな [x]⏎don't two |... (	n	👍⏎¦v
b WORLD </b> -|-⏎	2vd	b WORLD </b> |-	n	-⏎¦v
## repeat
⏎⏎⇥<p>hi</p>⏎- 😀foo_bar⏎three⇥ét|é <d> one⏎	dw.	⏎⏎⇥<p>hi</p>⏎- 😀foo_bar⏎three⇥ét|d> one⏎	n	<¦v
"q r"  42|❤️	dw.	"q r"  |4	n	2¦v
⏎    😀 f(a, b) { c }  ⏎three 's|' 'naïve⏎	dw..	⏎    😀 f(a, b) { c }  ⏎three '|s⏎	n	naïve¦v
three (a |b) naïve⏎  - WORLD⇥Stop!⏎	dw..	three (a| ⏎  - WORLD⇥Stop!⏎	n	naïve¦v
Why? x⇥don't⏎    -- <d|>  <i>x y</i> 日本⇥)⏎⏎ ❤️  ⏎	dd.	Why? x⇥don't⏎ |❤️  ⏎	n	⏎¦V
café⏎z.z ❤️ z.z two⏎日本 42[1, [2]] ⏎)⏎don't| Why? 😀 f(a, b) { c }⏎	dd.	café⏎z.z ❤️ z.z two⏎日本 42[1, [2]] ⏎|)	n	⏎¦V
⏎so.) z.z| 's' 日本 ...⇥a-b	x3.	⏎so.) z.z| 日本 ...⇥a-b	n	's'¦v
  - 日本 End. WORLD⏎End. </b|> <d> ⏎"q r" 's' "q r"⏎Stop! !? 42 ( z.z ...	x3.	  - 日本 End. WORLD⏎End. </b|> ⏎"q r" 's' "q r"⏎Stop! !? 42 ( z.z ...	n	 <d¦v
\ a⇥a|-b (⏎⏎	2x.	\ a⇥|a⏎⏎	n	 (¦v
⏎⏎( foo_bar [x|] a-b⏎日本	2x.	⏎⏎( foo_bar [x|b⏎日本	n	a-¦v
(⏎`t u` a⇥f(|a, b) one⇥{ c }⏎... naïve⏎	2x3.	(⏎`t u` a⇥f(| one⇥{ c }⏎... naïve⏎	n	 b)¦v
WORLDHello t [x] 42⏎ End.⏎!? | (a b) 42	2x3.	WORLDHello t [x] 42⏎ End.⏎!? |) 42	n	a b¦v
one f(a, b) ( z.z ⏎|⏎日本tx ( End. ...日本	cwx<Esc>w.	one f(a, b) ( z.z ⏎x⏎|xtx ( End. ...日本	n	日本¦v
  |- Why? \ (a b) foo_bar three (⏎ <i>x y</i> "⏎'s' <i>x y</i> " \"⏎⇥⇥!?⇥x  Stop!  ⏎café"q r"  	cwx<Esc>w.	  x |x? \ (a b) foo_bar three (⏎ <i>x y</i> "⏎'s' <i>x y</i> " \"⏎⇥⇥!?⇥x  Stop!  ⏎café"q r"  	n	Why¦v
⇥(a b) f(a, b) 42 [1, [2]]⏎⏎⏎日本 <i>x y</i> |日本 !? <b>⇥(⏎</b> <i>x y</i> (a b)⇥'  two	ix<Esc>.	⇥(a b) f(a, b) 42 [1, [2]]⏎⏎⏎日本 <i>x y</i> |xx日本 !? <b>⇥(⏎</b> <i>x y</i> (a b)⇥'  two	n	z¦v
f(a, b) [x] </b> かな⏎❤️ t t かな ( thre|e⏎  - tx </b> " x⏎z.z  ❤️ Stop!⏎	ix<Esc>.	f(a, b) [x] </b> かな⏎❤️ t t かな ( thre|xxe⏎  - tx </b> " x⏎z.z  ❤️ Stop!⏎	n	z¦v
W|hy?	3ix<Esc>.	Wxxxx|xxhy?	n	z¦v
 \|" two ...  日本⏎日本 three [x] { c }⏎<d> a⏎	3ix<Esc>.	 \xxxx|xx" two ...  日本⏎日本 three [x] { c }⏎<d> a⏎	n	z¦v
été `t u`  b ...⏎{ c }⏎<b> 👍 Hello⏎WORL|D )	ox<Esc>.	été `t u`  b ...⏎{ c }⏎<b> 👍 Hello⏎WORLD )⏎x⏎|x	n	z¦v
 |a-b⏎⏎<d> <b>⏎so.) don't <i>x y</i> 42	ox<Esc>.	 a-b⏎x⏎|x⏎⏎<d> <b>⏎so.) don't <i>x y</i> 42	n	z¦v
|⇥café (a b) !?  \"⏎かな `t u` a-b⏎	Ax<Esc>j.	⇥café (a b) !?  \"x⏎かな `t u` a-b|x⏎	n	z¦v
    |one b naïve  !?  don't⏎  ⏎	Ax<Esc>j.	    one b naïve  !?  don'tx⏎  |x⏎	n	z¦v
⏎かな  ⏎日本⏎naïve 's' 日本(a b)⏎so.|) "q r"  's'⇥!? b (a b)	ciwx<Esc>w.	⏎かな  ⏎日本⏎naïve 's' 日本(a b)⏎sox |xq r"  's'⇥!? b (a b)	n	"¦v
End. \ </b> '|s'	ciwx<Esc>w.	End. \ </b> 'x|x	n	'¦v
❤️ | \" z.z かな 	A日本<Esc>j.	❤️  \" z.z かな 日本日|本	n	z¦v
café WORLD t <p>hi</p> " Stop!⏎|Why? WORLD⏎    don't !? ❤️ (a b) { c }⏎tx )⇥a  --⇥tx 👍⏎	A日本<Esc>j.	café WORLD t <p>hi</p> " Stop!⏎Why? WORLD日本⏎    don't !? ❤️ (a b) { c }日|本⏎tx )⇥a  --⇥tx 👍⏎	n	z¦v
`t u` 日本 Stop!⏎⇥⇥a-b 42⇥don't⏎  two " 日本 <b>⏎|  - ❤️ [x]	>>.	`t u` 日本 Stop!⏎⇥⇥a-b 42⇥don't⏎  two " 日本 <b>⏎      |- ❤️ [x]	n	z¦v
42 don't⏎Why?  tx '⏎don't three don't ca|fé t [x]⏎(a b) naïve  f(a, b)⏎	>>.	42 don't⏎Why?  tx '⏎    |don't three don't café t [x]⏎(a b) naïve  f(a, b)⏎	n	z¦v
😀 <b>⏎WORLD|( ❤️ 	~.	😀 <b>⏎WORLD( |❤️ 	n	z¦v
  - b |'s' <d> { c }⏎⏎⏎( 	~.	  - b 'S|' <d> { c }⏎⏎⏎( 	n	z¦v
(a b) ' "q r" ❤️⏎  [1, [2|]] été z.z' one⏎	J.	(a b) ' "q r" ❤️⏎  [1, [2]] été z.z' on|e	n	z¦v
⇥⇥👍 t x⏎Why? <i>x y</i> WOR|LD ❤️ one⏎z.z x Hello three three⏎tx a-b かな	J.	⇥⇥👍 t x⏎Why? <i>x y</i> WORLD ❤️ one z.z x Hello three three| tx a-b かな	n	z¦v
café |a-b Why? été tx  👍⏎	rzl.	café z|zb Why? été tx  👍⏎	n	z¦v
 | ⏎naïve 👍 's'  \" </b> t  ⏎😀 --⏎End. (a b)⏎⏎	rzl.	 |z⏎naïve 👍 's'  \" </b> t  ⏎😀 --⏎End. (a b)⏎⏎	n	z¦v
f(a, b)⏎H|ello so.) Stop!  \"`t u`⏎so.)⇥'s' "q r"	p.	f(a, b)⏎Hez|zllo so.) Stop!  \"`t u`⏎so.)⇥'s' "q r"	n	z¦v
[x]⏎one⏎⇥... (⇥)⏎'s' so.) <d|>	p.	[x]⏎one⏎⇥... (⇥)⏎'s' so.) <d>z|z	n	z¦v
    <i>x y</i> { c }<d> --⏎'s' 😀 |naïve⏎café⏎"q r"	vld.	    <i>x y</i> { c }<d> --⏎'s' 😀 |e⏎café⏎"q r"	n	ïv¦v
  -| a-b⏎  - b -- café	vld.	  |-⏎  - b -- café	n	-b¦v
⏎|one かな a 😀 ... été  ⏎日本	vlU.	⏎|ONe かな a 😀 ... été  ⏎日本	n	z¦v
\" !? a-b| two⏎so.)⏎⏎	vlU.	\" !? a-b| Two⏎so.)⏎⏎	n	z¦v
!? <p>hi</|p>⏎⇥⏎Why? <i>x y</i>⏎	Vd.	|Why? <i>x y</i>⏎	n	⇥⏎¦V
  <p>hi</p>⏎  so.) 日本"q| r" <i>x y</i> foo_bar <p>hi</p>⏎so.)  <b> b  ⏎(a b) 's'  's' ... 日本 !?	Vd.	  <p>hi</p>⏎|(a b) 's'  's' ... 日本 !?	n	so.)  <b> b  ⏎¦V
) -- <i>x y</i> café<b>⏎❤️ -- \" かな| `t u`⏎f(a, b) foo_bar a⏎(⏎	diw.	) -- <i>x y</i> café<b>⏎❤️ -- \" かな|t u`⏎f(a, b) foo_bar a⏎(⏎	n	`¦v
x [x]| don't Why? Stop!  ⏎⇥f(a, b) so.)⇥`t u` z.z  naïve  	diw.	x [x]|'t Why? Stop!  ⏎⇥f(a, b) so.)⇥`t u` z.z  naïve  	n	don¦v
 two so.|) Stop!⏎⏎" x 😀 ' z.z t⏎- naïve -- 'two so.) 	dap.	|	n	" x 😀 ' z.z t⏎- naïve -- 'two so.) ⏎¦V
⇥x 42 ..|.⏎`t u` café so.) z.z "  a-b⏎⏎😀 </b>  ⏎"q r"  \ 's' "q r" 42⇥"q r"⏎	dap.	|	n	😀 </b>  ⏎"q r"  \ 's' "q r" 42⇥"q r"⏎⏎¦V
|⏎caféWORLDx café⏎かな \" !?\" x⏎	xu	|⏎caféWORLDx café⏎かな \" !?\" x⏎	n	z¦v
End|.⏎かな	xuu	End|.⏎かな	n	.¦v
  - Hello⇥`t| u`⇥( -- f(a, b) three⏎<i>x y</i> Why?⏎	ddu	  |- Hello⇥`t u`⇥( -- f(a, b) three⏎<i>x y</i> Why?⏎	n	  - Hello⇥`t u`⇥( -- f(a, b) three⏎¦V
' <i>x y</i>  `t u` a⏎  \ été t z.z ( two ⏎z|.z ⏎don't⏎[1, [2]]	ddu	' <i>x y</i>  `t u` a⏎  \ été t z.z ( two ⏎|z.z ⏎don't⏎[1, [2]]	n	z.z ⏎¦V
- 😀⇥t |<p>hi</p>⏎⏎	dwdw2u	- 😀⇥t |<p>hi</p>⏎⏎	n	p¦v
's' a-b -- (a b)⏎⏎[x]  two| ... 's'⏎\ b Stop!  \ été	dw.u	's' a-b -- (a b)⏎⏎[x]  two|... 's'⏎\ b Stop!  \ été	n	... ¦v
one (⇥don't [x] `t u|`<d>	dw.u	one (⇥don't [x] `t u|d>	n	d¦v
{ c } été x⇥\⏎日本 Stop! )⏎⏎E|nd. 42 ❤️ ' [1, [2]]'s'⏎-- \ "	xu<C-r>	{ c } été x⇥\⏎日本 Stop! )⏎⏎E|d. 42 ❤️ ' [1, [2]]'s'⏎-- \ "	n	n¦v
</b> 's' f(a, b) "q r" <i>x y</i>⏎  日本t naïve [x] Why?⏎⇥⇥</b>`t u` Stop! ) </|b> a-b  ⏎b⏎café "q r" Why? " End.  	xu<C-r>	</b> 's' f(a, b) "q r" <i>x y</i>⏎  日本t naïve [x] Why?⏎⇥⇥</b>`t u` Stop! ) </|> a-b  ⏎b⏎café "q r" Why? " End.  	n	b¦v
かな| 日本 x \⏎	xxuu2<C-r>	かな|本 x \⏎	n	日¦v
\ café (  ... 👍 (a b)⏎⏎ <b> <b> café a-b `t u`  Why?⏎か|な ( f(a, b) Hello café '	xxuu2<C-r>	\ café (  ... 👍 (a b)⏎⏎ <b> <b> café a-b `t u`  Why?⏎か|( f(a, b) Hello café '	n	 ¦v
"q r"{ c } [1, [2]]⏎|naïve 😀 !?  <b> --  WORLD	dwu<C-r>	"q r"{ c } [1, [2]]⏎|😀 !?  <b> --  WORLD	n	naïve ¦v
 foo_bar W|ORLD <d> tx End.⏎'s'' 日本 WORLD Hello <i>x y</i> ⏎⏎	dwu<C-r>	 foo_bar W|<d> tx End.⏎'s'' 日本 WORLD Hello <i>x y</i> ⏎⏎	n	ORLD ¦v
) tx⏎tx "⇥b Stop!⏎" End. Hello| \⏎café !? f(a, b) Hello 's' )  ⏎<p>hi</p> don't two two	cwab<Esc>u	) tx⏎tx "⇥b Stop!⏎" End. Hello| \⏎café !? f(a, b) Hello 's' )  ⏎<p>hi</p> don't two two	n	 ¦v
t⇥End. x one⏎ét|é { c }⏎⇥⇥かな "⏎⏎<d> café x  ...  a-b⏎	ix<Esc>.iy<Esc>u	t⇥End. x one⏎ét|xxé { c }⏎⇥⇥かな "⏎⏎<d> café x  ...  a-b⏎	n	z¦v
" (a b) z.z42 <i>|x y</i>⏎x	ix<Esc>.iy<Esc>u	" (a b) z.z42 <i>|xxx y</i>⏎x	n	z¦v
f(a, b) W|ORLD	oa<CR>b<Esc>u	f(a, b) W|ORLD	n	z¦v
  - (a b)  </b>⏎a ⏎👍⏎|	ggdGu	  |- (a b)  </b>⏎a ⏎👍⏎	n	  - (a b)  </b>⏎a ⏎👍⏎⏎¦V
⇥`t u`Hello End.⏎three⏎a-b(a b)⏎<p>|hi</p> 👍 three Stop!⏎WORLD⏎	ggdGu	⇥|`t u`Hello End.⏎three⏎a-b(a b)⏎<p>hi</p> 👍 three Stop!⏎WORLD⏎	n	⇥`t u`Hello End.⏎three⏎a-b(a b)⏎<p>hi</p> 👍 three Stop!⏎WORLD⏎⏎¦V
## macro
⇥</b> |one one [1, [2]] (a b)	qqxq@q	⇥</b> |e one [1, [2]] (a b)	n	n¦v
</b> Stop!|  ⏎naïve WORLD café 42 \ one ⏎two [x])	qqxq@q	</b> Stop|!⏎naïve WORLD café 42 \ one ⏎two [x])	n	 ¦v
⏎tx  Why? two t |(	qqdwq2@q	⏎tx  Why? two| 	n	t¦v
He|llo⏎	qqdwq2@q	|⏎	n	H¦v
<p>hi<|/p> (a b)⏎\" [x] \ 😀⏎⏎	qqA-<Esc>jq2@q	<p>hi</p> (a b)-⏎\" [x] \ 😀-⏎-⏎|	n	z¦v
x "naïve⇥été fo|o_bar	qqA-<Esc>jq2@q	x "naïve⇥été foo_bar-|-	n	z¦v
<i>x y</|i>⏎	qqI-<Esc>jq@q@@	-<i>x y</i>⏎|--	n	z¦v
日本 !? 42 |かな two⏎⏎⏎Why? ❤️  foo_bar so.) don't⏎かな⇥<i>x y</i> été⏎	qqI-<Esc>jq@q@@	-日本 !? 42 かな two⏎-⏎-⏎|Why? ❤️  foo_bar so.) don't⏎かな⇥<i>x y</i> été⏎	n	z¦v
-- |z.z	qqf dlq9@q	-- |.z	n	z¦v
⇥⇥th|ree '⏎  ⏎👍⇥<b>  <d>⏎	qqf dlq9@q	⇥⇥three|'⏎  ⏎👍⇥<b>  <d>⏎	n	 ¦v
|\⏎⏎⇥日本⇥naïve 日本⏎❤️ -- été 👍 </b> (  ⏎so.) 	qqdwq@q.	⇥|日本⇥naïve 日本⏎❤️ -- été 👍 </b> (  ⏎so.) 	n	⏎¦V
two⏎👍|( a one  ⏎42	qqdwq@q.	two⏎|👍⏎42	n	one  ¦v
⇥<d>  -- !? Stop! !?⇥x ⏎<d> |naïve⏎⇥⏎	qqxjq9@qu	⇥<d>  -- !? Stop! !?⇥x ⏎<d> aïve⏎|⇥⏎	n	⇥¦v
</b>  ⏎été 42 👍 don|'t⏎⏎" [1, [2]]	qqxjq9@qu	</b>  ⏎été 42 👍 dont⏎|⏎" [1, [2]]	n	"¦v
  's' ❤️⏎(😀 z.z <p>hi</p>⏎  don't <d> |<d> "	qqciwx<Esc>wq2@q	  's' ❤️⏎(😀 z.z <p>hi</p>⏎  don't <d> xdx |x	n	"¦v
- "q r" \ naïve (a b)⏎<p>hi</p> f(a, b) a-|b' <p>hi</p> t⏎) <d> かな 42  <b>⏎{ c } (a b) End.⇥</b> été⏎a-b⏎	qqciwx<Esc>wq2@q	- "q r" \ naïve (a b)⏎<p>hi</p> f(a, b) a-xx xp|>hi</p> t⏎) <d> かな 42  <b>⏎{ c } (a b) End.⇥</b> été⏎a-b⏎	n	<¦v
## search
!? b(a b)⏎a <p>hi</p>⏎⇥⇥thre|e b  { c } ⏎' <i>x y</i> <d>⏎  - ) { c } two	/a<CR>	!? b(|a b)⏎a <p>hi</p>⏎⇥⇥three b  { c } ⏎' <i>x y</i> <d>⏎  - ) { c } two	n	z¦v
<p>hi</p>f(a, b) ❤️ WORLD \"⏎    don't E|nd. x x  </b>⏎⏎ ' f(a, b) x <b>⏎  	/a<CR>	<p>hi</p>f(a, b) ❤️ WORLD \"⏎    don't End. x x  </b>⏎⏎ ' f(|a, b) x <b>⏎  	n	z¦v
[x] ⏎(a b) three !|?	?a<CR>	[x] ⏎(|a b) three !?	n	z¦v
<p>hi</p> a-b [1, [2]] é|té⇥a-b )	?a<CR>	<p>hi</p> |a-b [1, [2]] été⇥a-b )	n	z¦v
⏎⇥tx naïve ... </b>⏎one don't⏎End. 's' --⏎⇥'s' <|i>x y</i> End.  ⏎	2/a<CR>	⏎⇥tx n|aïve ... </b>⏎one don't⏎End. 's' --⏎⇥'s' <i>x y</i> End.  ⏎	n	z¦v
's' [1, [2]]⏎😀  \  's'⇥naïve foo|_barone 	2/a<CR>	's' [1, [2]]⏎😀  \  's'⇥n|aïve foo_barone 	n	z¦v
( so.)<p>hi</p> ❤️ <p>hi</p> --⏎<p>hi</p> </b> WOR|LD WORLD⇥... naïve 	/o<CR>n	( s|o.)<p>hi</p> ❤️ <p>hi</p> --⏎<p>hi</p> </b> WORLD WORLD⇥... naïve 	n	z¦v
's' don't`t u` "⏎[x] WORLD  ⏎( "q r"⏎café |42(⏎ --	/o<CR>n	's' d|on't`t u` "⏎[x] WORLD  ⏎( "q r"⏎café 42(⏎ --	n	z¦v
😀 (a b) <i>x y</i>⏎Hello 42⏎<b> ) three Why? a-b "⏎<i>x y</i> <d> three 42 42 |'s'	/o<CR>N	😀 (a b) <i>x y</i>⏎Hell|o 42⏎<b> ) three Why? a-b "⏎<i>x y</i> <d> three 42 42 's'	n	z¦v
a-b \"  ⏎\⏎ so|.) x かな⏎	/o<CR>N	a-b \"  ⏎\⏎ s|o.) x かな⏎	n	z¦v
⇥⇥Why? a-b \"a-b⏎( café <i>x y</i>👍 été⏎... かな WORLD |café⏎  don't b don't Why?⏎❤️ ' <i>x y</i> x Why? f(a, b)⏎	?o<CR>n	⇥⇥Why? a-b \"a-b⏎( café <i>x y</i>👍 été⏎... かな WORLD café⏎  d|on't b don't Why?⏎❤️ ' <i>x y</i> x Why? f(a, b)⏎	n	z¦v
café <p>hi</p|> so.)⇥été⏎⏎- three !? ( "q r"	?o<CR>n	café <p>hi</p> s|o.)⇥été⏎⏎- three !? ( "q r"	n	z¦v
...⇥z.z⏎foo_bar (a b) so.)⏎👍  "q r" <i>x y</i> \⏎- <p>hi</p>| )⇥x⏎three f(a, b) <p>hi</p> f(a, b)⏎	?o<CR>N	...⇥z.z⏎f|oo_bar (a b) so.)⏎👍  "q r" <i>x y</i> \⏎- <p>hi</p> )⇥x⏎three f(a, b) <p>hi</p> f(a, b)⏎	n	z¦v
café Why? { c }⏎) ) three 42 two <i>x| y</i> ⏎	?o<CR>N	café Why? { c }⏎) ) three 42 tw|o <i>x y</i> ⏎	n	z¦v
{ c } 42⏎かな t|x tx  Stop!	/o<CR>2n	{ c } 42⏎かな tx tx  St|op!	n	z¦v
{ c |} two 日本 b  f(a, b)	/o<CR>2n	{ c } tw|o 日本 b  f(a, b)	n	z¦v
z.z café⏎| café f(a, b)⏎	*	z.z |café⏎ café f(a, b)⏎	n	z¦v
|[1, [2]] \ café WORLD 日本⏎z.z 😀 Hello Why? <b> 👍⏎	*	[|1, [2]] \ café WORLD 日本⏎z.z 😀 Hello Why? <b> 👍⏎	n	z¦v
( "q r" </b|> naïve⏎<b>  (a b) "q r" '⏎- z.z t !? <d>  one 42	#	( "q r" </b> |naïve⏎<b>  (a b) "q r" '⏎- z.z t !? <d>  one 42	n	z¦v
one b naïve three⏎⏎...⏎f(a,| b) z.z foo_bar かな \	#	one |b naïve three⏎⏎...⏎f(a, b) z.z foo_bar かな \	n	z¦v
foo_ba|r⏎⏎z.z ' \" a-b <p>hi</p> 😀⏎a-b⏎one⇥42a t⏎	*n	|foo_bar⏎⏎z.z ' \" a-b <p>hi</p> 😀⏎a-b⏎one⇥42a t⏎	n	z¦v
a⏎⏎{ c } </b>⏎ |</b> a	*n	a⏎⏎{ c } </b>⏎ </|b> a	n	z¦v
z.z <i>x y</i> ' [x]⏎(a b)  Why?⏎42 [1, [2]]z.z End. ⏎a-b 42 日本⏎two <i>x y|</i> b⏎	#N	z.z <i>x y</i> ' [x]⏎(a b)  Why?⏎42 [1, [2]]z.z End. ⏎a-b 42 日本⏎two <i>x y</|i> b⏎	n	z¦v
⇥`t u` c|afé "⏎	#N	⇥`t u` |café "⏎	n	z¦v
日本⇥(⏎日本 "q r" { |c }  Hello⏎⏎42 <i>x y</i> (a b) t Hello <b>	d/a<CR>	日本⇥(⏎日本 "q r" { |a b) t Hello <b>	n	c }  Hello⏎⏎42 <i>x y</i> (¦v
⏎  <d>| WORLD⏎(⏎café	d/a<CR>	⏎  <d>|afé	n	 WORLD⏎(⏎c¦v
- tx ' f(a|, b) ⏎two tx three⇥(a b) '⏎⇥⏎  - </b> <p>hi</p> so.) '	d?a<CR>	- tx ' f(|, b) ⏎two tx three⇥(a b) '⏎⇥⏎  - </b> <p>hi</p> so.) '	n	a¦v
- ... ❤️⏎\" End|. ' \" naïve  [x]	d?a<CR>	- ... ❤️⏎\" End|aïve  [x]	n	. ' \" n¦v
⏎) <p>hi</p> a-b  WORLD😀⏎|⏎😀⏎- [x] [1, [2]] "	dn	⏎) <p>hi</p> a-b  WORLD😀⏎|⏎😀⏎- [x] [1, [2]] "	n	z¦v
"<d> foo_barかな 日本End.⏎<|i>x y</i>⏎<b> 's'f(a, b) café ) 	y/o<CR>	"<d> f|oo_barかな 日本End.⏎<i>x y</i>⏎<b> 's'f(a, b) café ) 	n	oo_barかな 日本End.⏎<¦v
  - 's' -- <p>hi</p>42⏎\ été z.z one  ⏎tx⏎...⏎naïve caf|é⏎	y/o<CR>	  - 's' -- <p>hi</p>42⏎\ été z.z |one  ⏎tx⏎...⏎naïve café⏎	n	one  ⏎tx⏎...⏎naïve caf¦v
😀 !?⇥`t u` (a b) Stop! b  ⏎|- `t u` a-b⏎so.)⏎ café café café t Hello "	c/o<CR>x<Esc>	😀 !?⇥`t u` (a b) Stop! b  ⏎|xo.)⏎ café café café t Hello "	n	- `t u` a-b⏎s¦v
z.zb  naïve tx b⏎- ❤️ .|.. z.z!? <i>x y</i> <b>⏎End. `t u` (a b)⏎⏎Hello⏎	c/o<CR>x<Esc>	z.zb  naïve tx b⏎- ❤️ .|xo⏎	n	.. z.z!? <i>x y</i> <b>⏎End. `t u` (a b)⏎⏎Hell¦v
' [|1, [2]]  "q r" (a b) <p>hi</p> don't⏎ かな so.) 's' \"⏎<p>hi</p><p>hi</p>⏎'s' b (a b) <b>⏎	/zq<CR>	' [|1, [2]]  "q r" (a b) <p>hi</p> don't⏎ かな so.) 's' \"⏎<p>hi</p><p>hi</p>⏎'s' b (a b) <b>⏎	n	z¦v
.|..  ( 's'⏎  ⏎<p>hi</p> three { c }	d/zq<CR>	.|..  ( 's'⏎  ⏎<p>hi</p> three { c }	n	z¦v
## mark
⏎⇥|a-b ❤️ café	majd'a	|	n	⇥a-b ❤️ café⏎¦V
<i>x y</i> two thr|ee	majd'a	|	n	<i>x y</i> two three⏎¦V
z|.z ⏎- (a b) 's'	makd'a	|- (a b) 's'	n	z.z ⏎¦V
f(a, b) tx |<p>hi</p> don't  --	makd'a	|	n	f(a, b) tx <p>hi</p> don't  --⏎¦V
    "| <i>x y</i>⏎  ' f(a, b)⇥three  `t u`⏎  - ...⇥End.⏎(a b) <b> so.) !? Hello⏎⇥日本	mawd`a	    "|<i>x y</i>⏎  ' f(a, b)⇥three  `t u`⏎  - ...⇥End.⏎(a b) <b> so.) !? Hello⏎⇥日本	n	 ¦v
two Stop! one |{ c } "⏎[x]  z.z Hello 's'⏎⏎⏎x 42x f(a, b)⇥!? "q r"	mawd`a	two Stop! one |c } "⏎[x]  z.z Hello 's'⏎⏎⏎x 42x f(a, b)⇥!? "q r"	n	{ ¦v
[x] 's'|t⏎<i>x y</i> été --	mawwd`a	[x] 's'|i>x y</i> été --	n	t⏎<¦v
(a b) WORLD 日本 Why? t|  	mawwd`a	(a b) WORLD 日本 Why? t| 	n	 ¦v
naïve| !? (a b) `t u`⏎- !? "⏎Why?⏎    naïve WORLD ❤️ -- ' 👍	mawy`a	naïve| !? (a b) `t u`⏎- !? "⏎Why?⏎    naïve WORLD ❤️ -- ' 👍	n	 ¦v
    |f(a, b)😀 x <d> Why? 👍⏎    b [x]⏎⇥⇥--⇥) two ) <i>x y</i> ❤️	majjd'a	|	n	    f(a, b)😀 x <d> Why? 👍⏎    b [x]⏎⇥⇥--⇥) two ) <i>x y</i> ❤️⏎¦V
-- " | a-b f(a, b)⏎	majjd'a	|	n	-- "  a-b f(a, b)⏎⏎¦V
⏎⏎<b> t <i>x y</i>⏎ <|b> t😀{ c } Why? naïve	Gdgg''	|	n	⏎⏎<b> t <i>x y</i>⏎ <b> t😀{ c } Why? naïve⏎¦V
a-b one foo_bar⏎tx x '⏎three⏎|	Gdgg''	|	n	a-b one foo_bar⏎tx x '⏎three⏎⏎¦V
( a-b⏎' 日本⏎⏎⏎|a -- two  ( z.z	Gd''	|	n	( a-b⏎' 日本⏎⏎⏎a -- two  ( z.z⏎¦V
⇥|⇥!? ( tx<p>hi</p> End. '⏎<b>	Gd''	|	n	⇥⇥!? ( tx<p>hi</p> End. '⏎<b>⏎¦V
...b ⏎- [1|, [2]]⇥...⏎⏎かな { c } かな <i>x y</i> ... End.⏎- one "q r" { c } ( --	ggG``	|...b ⏎- [1, [2]]⇥...⏎⏎かな { c } かな <i>x y</i> ... End.⏎- one "q r" { c } ( --	n	z¦v
 x Hello ... naïve two⏎foo_bar 😀 -- b "q r"⏎one 's'⏎  |x !?one...	ggG``	 |x Hello ... naïve two⏎foo_bar 😀 -- b "q r"⏎one 's'⏎  x !?one...	n	z¦v
⏎|	G``	|⏎	n	z¦v
<b>⇥a⏎かな日本 Hello <b>⏎⏎|<i>x y</i>  	G``	|<b>⇥a⏎かな日本 Hello <b>⏎⏎<i>x y</i>  	n	z¦v
  do|n't⏎	maddjd'a	|	n	  don't⏎¦V
[1, [2]]⇥</b> [x|] été  ⏎(⏎{ c } ❤️	maddjd'a	(⏎|{ c } ❤️	n	[1, [2]]⇥</b> [x] été  ⏎¦V
End. 😀⇥don't⏎é|té one <b> ) 42⏎naïve ❤️ \ !? "q r" ...⏎⏎	maix<Esc>w`a	End. 😀⇥don't⏎é|xté one <b> ) 42⏎naïve ❤️ \ !? "q r" ...⏎⏎	n	z¦v
so.) Stop! (  don't z.z⏎[1, [2]]⏎|<d> tx⏎Why?⏎	maix<Esc>w`a	so.) Stop! (  don't z.z⏎[1, [2]]⏎|x<d> tx⏎Why?⏎	n	z¦v
## insert keys
⏎|a⏎</b>	iab cd<C-w><Esc>	⏎ab| a⏎</b>	n	z¦v
" [x|]	iab cd<C-w><Esc>	" [xab| ]	n	z¦v
tx a ) café42⇥x⏎"q r" "foo_ba|r foo_bar⏎	iab cd<C-u>x<Esc>	tx a ) café42⇥x⏎"q r" "foo_ba|xr foo_bar⏎	n	z¦v
b b tx⏎⇥⇥End.⏎|	iab cd<C-u>x<Esc>	b b tx⏎⇥⇥End.⏎|x	n	z¦v
b かな <p>hi</p>⏎f(a, b) ( 's' b  [1, [2]]<i>x y</i>⏎⇥⇥WORLD |x a tx⏎	yiwA<C-r>0<Esc>	b かな <p>hi</p>⏎f(a, b) ( 's' b  [1, [2]]<i>x y</i>⏎⇥⇥WORLD x a tx|x⏎	n	x¦v
\" <b> (⏎tx "q r" かな )⏎" ) [x]⏎かな t \"| tx <p>hi</p>	yiwA<C-r>0<Esc>	\" <b> (⏎tx "q r" かな )⏎" ) [x]⏎かな t \" tx <p>hi</p>| 	n	 ¦v
- 42 foo_bar ' </b>⇥[1, [2]]⏎End|. </b> `t u` かな⏎	ix<Del><Esc>	- 42 foo_bar ' </b>⇥[1, [2]]⏎End|x </b> `t u` かな⏎	n	z¦v
</b> |<i>x y</i>⏎  - z.z <i>x y</i> End.⏎<i>x y</i> x ❤️⏎⇥Why?⏎	ix<Del><Esc>	</b> |xi>x y</i>⏎  - z.z <i>x y</i> End.⏎<i>x y</i> x ❤️⏎⇥Why?⏎	n	z¦v
Hello !?  so.)naïve three 😀⏎WORLD⏎Why? three St|op!⏎<i>x y</i>⏎  - <b> f(a, b) so.)⏎	ix<Left>y<Esc>	Hello !?  so.)naïve three 😀⏎WORLD⏎Why? three St|yxop!⏎<i>x y</i>⏎  - <b> f(a, b) so.)⏎	n	z¦v
[1, [2]] { c } ❤️ tw|o	ix<Left>y<Esc>	[1, [2]] { c } ❤️ tw|yxo	n	z¦v
⏎|foo_bar z.z x ) [1, [2]] 日本	A<BS><BS><Esc>	⏎foo_bar z.z x ) [1, [2]]| 	n	z¦v
<b> Wh|y?  	A<BS><BS><Esc>	<b> Why|?	n	z¦v
## fails
  - かな⏎|tx a-b f(a, b) \ ⏎⏎\ ⏎⇥<p>hi</p>	99999999>>	  - かな⏎  |tx a-b f(a, b) \ ⏎⏎  \ ⏎      <p>hi</p>	n	z¦v
⇥⏎かな⇥' [x] { c } one⇥two⏎a-b f(a, b)| <i>x y</i> so.) 👍⏎so.)  "'⏎  \" two	99999999>>	⇥⏎かな⇥' [x] { c } one⇥two⏎  |a-b f(a, b) <i>x y</i> so.) 👍⏎  so.)  "'⏎    \" two	n	z¦v
 👍  Stop! End.⇥👍 étéb⏎⇥\"⇥don't⏎Hello (a b)|⇥café )⏎	9999dd	 👍  Stop! End.⇥👍 étéb⏎⇥|\"⇥don't	n	Hello (a b)⇥café )⏎⏎¦V
  - </b>⏎<i>x y</i>⏎[x] |日本  <b> 's'⇥café \⏎( 😀 	9999dd	  - </b>⏎|<i>x y</i>	n	[x] 日本  <b> 's'⇥café \⏎( 😀 ⏎¦V
|!? t ❤️ WORLD	d99999999w	|	n	!? t ❤️ WORLD¦v
 x⏎日本⏎    [1, [2]] three `t u` かな !?<d>⏎one "q| r" café  "⏎- "	d99999999w	 x⏎日本⏎    [1, [2]] three `t u` かな !?<d>⏎one "|q	n	 r" café  "⏎- "¦v
⏎-| 's' [x]⇥❤️ a don't⏎    so.) x  café⏎	99999999999x	⏎|-⏎    so.) x  café⏎	n	 's' [x]⇥❤️ a don't¦v
été⏎日本 so.) End. \|"⏎  - `t u`  日本⏎  - 👍 " one	99999999999x	été⏎日本 so.) End. |\⏎  - `t u`  日本⏎  - 👍 " one	n	"¦v
Hello |<b>	fZx	Hello |b>	n	<¦v
three x Why?  !?⏎42 z.z été⏎a Hellob</b> café so.)⏎👍 ❤️ かな b ( on|e	fZx	three x Why?  !?⏎42 z.z été⏎a Hellob</b> café so.)⏎👍 ❤️ かな b ( o|n	n	e¦v
o|ne (⏎Hello⏎'⏎b ) z.z⏎`t u`Stop! Stop!  (⇥b⏎	dfZ	o|ne (⏎Hello⏎'⏎b ) z.z⏎`t u`Stop! Stop!  (⇥b⏎	n	z¦v
`t u` " Why? `t |u`⏎End. \" so.)  <b> "q r"	diZ	`t u` " Why? `t |u`⏎End. \" so.)  <b> "q r"	n	z¦v
⏎\ Stop!⇥<i>x y</|i>⏎- two </b>  42⏎	99k	|⏎\ Stop!⇥<i>x y</i>⏎- two </b>  42⏎	n	z¦v
b⏎<i|>x y</i> Stop! naïve⏎{ c } f(a, b) t  so.)⏎⏎  t été [x] 👍	99k	|b⏎<i>x y</i> Stop! naïve⏎{ c } f(a, b) t  so.)⏎⏎  t été [x] 👍	n	z¦v
!? End.⏎⇥</b> -- { |c } <b> t WORLD⏎    <i>x y</i> { c } two \ { c } ❤️⏎	99jx	!? End.⏎⇥</b> -- { c } <b> t WORLD⏎    <i>x y</i> { c } two \ { c } ❤️⏎|	n	z¦v
かな⏎f(a, b)⏎- so.)⏎    a-b End. (a| b) ' --⏎	99jx	かな⏎f(a, b)⏎- so.)⏎    a-b End. (a b) ' --⏎|	n	z¦v
  ⏎ ⏎    42 (a b|)⏎</b>z.z naïve \ "q r"⏎	d99j	  ⏎| 	n	    42 (a b)⏎</b>z.z naïve \ "q r"⏎⏎¦V
😀 <p>hi</p> a-b </b>⇥"⏎so.)  so.)⇥ca|fé three⏎    (a b) 日本 [1, [2]] ) ⏎	d99j	|😀 <p>hi</p> a-b </b>⇥"	n	so.)  so.)⇥café three⏎    (a b) 日本 [1, [2]] ) ⏎⏎¦V
End. \" z.z foo_bar⏎⏎  Stop! End.⏎ café t |WORLD End.-- [1, [2]]⏎	d99k	|	n	End. \" z.z foo_bar⏎⏎  Stop! End.⏎ café t WORLD End.-- [1, [2]]⏎¦V
⏎" WORLD so.)⏎⇥[1, [|2]]  \" " ...⏎ 	d99k	| 	n	⏎" WORLD so.)⏎⇥[1, [2]]  \" " ...⏎¦V
## sequence
⇥⏎  don't ❤️ café été⏎x WORLD </b>  日本 [x] f(a, b|)⏎  - 日本  Hello{ c } z.z⇥été⏎👍⏎⇥⇥été a⇥(a b)	"0yi)¦Oab<Esc>¦vI<BS>x<Esc>¦qq2gU2ibq¦@q¦D¦u	⇥⏎  don't ❤️ café été|xab⏎x WORLD </b>  日本 [x] f(a, b)⏎  - 日本  Hello{ c } z.z⇥été⏎👍⏎⇥⇥été a⇥(a b)	n	xab¦v
    かな かな⇥❤️ 日本 \"'s'⏎😀 <p>hi</p>| [1, [2]]⏎⏎	qq10xr Aab<BS><Esc>q¦@q¦qq~q¦@q¦dib¦u	    かな かな⇥❤️ 日本 \"'s'⏎😀 <p>hi</p |A⏎⏎	n	a¦v
"q r" End.⏎<d>⏎[1, [2]]| !? !? !? <i>x y</i>⏎😀 naïve⇥x かな⏎End.t <p>hi</p> End. )⏎⇥⇥</b> End. '⏎	3P¦>%	"q r" End.⏎<d>⏎[1, [2]]zz|z !? !? !? <i>x y</i>⏎😀 naïve⇥x かな⏎End.t <p>hi</p> End. )⏎⇥⇥</b> End. '⏎	n	z¦v
) { c }⏎ |   日本⏎  two x \" \" <p>hi</p>  foo_bar⏎⇥<p>hi</p> 42 b ⏎⏎	"bD¦.¦c'a😀<Esc>¦u¦.¦ci"é<Esc>¦5.	|) { c }	n	⏎  two x \" \" <p>hi</p>  foo_bar⏎⇥<p>hi</p> 42 b ⏎⏎⏎¦V
café 日本 |one <b> z.z⇥End.⏎t ... tx b`t u`⏎[x] aa ⏎tx </b> -- don't x été	aab<BS><Esc>¦.¦mb¦Fa¦u¦2c3asé<Esc>	|é	n	café 日本 oane <b> z.z⇥End.⏎t ... tx b`t u`⏎[x] aa ⏎tx </b> -- don't x été¦v
かな { c }⏎WORLDかな { c } 's' か|な x⏎"q r" </b>⏎⏎'s'b⏎- don't	.¦2N	かな { c }⏎WORLDかな { c } 's' か| x⏎"q r" </b>⏎⏎'s'b⏎- don't	n	な¦v
" Why?⏎WORLD don't <b> )⏎    naïve été don't⏎ | [x] don't 日本⏎⏎	V^p¦u¦.	" Why?⏎WORLD don't <b> )⏎    naïve été don't⏎|⏎	n	  [x] don't 日本⏎¦V
⏎three </b> Stop! (⇥t⏎-- Hello⏎⏎ so.) Why? naïve⏎"|q r"⏎	u¦qq3c99nZ<Esc>Sa<BS><BS>c<Esc>~q¦@q	⏎three </b> Stop! (⇥t⏎-- Hello⏎⏎ so.) Why? naïve|C⏎	n	"q r"⏎¦V
|" so.) !? { c }⏎a-b	.¦ma¦``¦1o(<Esc>¦"03>%¦mb¦.¦>gg	       |so.) !? { c }⏎  (⏎a-b	n	"¦v
tx ❤️ (a b)⏎<b>⏎ a WORLD 日本⇥a-b 😀⏎foo_bar  ' "q r" "q r" 's' a⏎a-b WORLD 日本日本 ) <i>x y</i>⏎  - a  a </b> <b> 👍 [x]⏎| 	.¦u¦ma¦10X	tx ❤️ (a b)⏎<b>⏎ a WORLD 日本⇥a-b 😀⏎foo_bar  ' "q r" "q r" 's' a⏎a-b WORLD 日本日本 ) <i>x y</i>⏎  - a  a </b> <b> 👍 [x]⏎| 	n	 ¦v
Why?⏎⏎so.) naïve  don'|t⏎{ c } WORLD ❤️⇥WORLD 👍⏎End.⏎⏎かな WORLD \	99X¦#¦ma¦.¦.¦.¦yy	Why?⏎⏎|t⏎{ c } WORLD ❤️⇥WORLD 👍⏎End.⏎⏎かな WORLD \	n	t⏎¦V
foo_bar⇥(a b) |<p>hi</p> <i>x y</i>	qqyygg"_10ca>日本<Esc>q¦@q¦r 	| oo_bar⇥(a b) <p>hi</p> <i>x y</i>	n	foo_bar⇥(a b) <p>hi</p> <i>x y</i>⏎¦V
{ c } ' ...⏎  ⏎three '  so.) tx⏎Hello ❤️ naïve two⏎) (a b) f(a, b) 's|'⏎⏎	P¦"13gUgU¦2?zq<CR>¦Cx<Esc>¦<C-r>	{ c } ' ...⏎  ⏎three '  so.) tx⏎Hello ❤️ naïve two⏎) (A B) F(A, B) 'S|x⏎⏎	n	Z'¦v
|a-b ❤️⏎	5D¦<C-r>¦.	|	n	a-b ❤️⏎⏎¦V
- (a b)⇥café<p>hi</p>  ⏎{ c } twoa⏎(a b) b [1, [2]] <i>x y</i> (⏎  x 日本⏎⏎</b>"q r" <d>⏎f(a, b)⇥c|afé  ' x 日本End.  	ma¦ciW日本<Esc>¦Vjiwd¦v''10/one<CR>i)J¦gv	|- (a b)⇥café<p>hi</p>  { c } twoa (a b) b [1, [2]] <i>x y</i> ( x 日本 </b>"q r" <d> f(a, b)⇥  ' x 日本End.  	v	日本¦v
- b ) |'⏎<p>hi</p> 😀⏎	gp¦rz¦tb¦10.¦Vx¦gvd¦vEap2ipd¦rz	|	n	<p>hi</p> 😀⏎¦V
... " Stop! été 42 "⏎)Stop!⏎[x]⏎!?-- <b>⏎Why? <d> '| かな	>aW¦ma¦d99aB¦u	... " Stop! été 42 "⏎)Stop!⏎[x]⏎!?-- <b>⏎Why? <d> '| かな	n	z¦v
⏎  - WORLD ...⏎' ⏎⇥⏎"q r" three [x]⏎<p>hi</p> b  <|d>	N¦gix<Esc>¦>k¦.¦u¦.¦<C-r>¦ma	⏎  - WORLD ...⏎  |' ⏎      ⏎  "q r" three [x]⏎  <p>hi</p> b  <xd>	n	z¦v
    ( so.) |café <b>	qqgUi>2D4aa<BS><BS>c<Esc>q¦@q¦x¦.¦Ca b<Esc>¦d2aB¦v2/zq<CR>jY¦<C-r>¦1.	a |b	n	    ( so.) café a b¦v
⏎... ⏎  - かな a-b (⏎- <b> !?⏎⏎[x] |(a b) foo_bar  ⏎	2.¦u¦u¦.	⏎... ⏎  - かな a-b (⏎- <b> !?⏎⏎[x] | b) foo_bar  ⏎	n	(a¦v
( o|ne été 	v3l|P¦X¦u¦4di[¦mb¦`a¦gIone<CR>two<Esc>	one⏎tw|oze été 	n	z¦v
|	.¦P¦gvd¦.¦4r<CR>¦.¦w	zz|z	n	z¦v
|⏎42	ma¦y+¦.¦3?zq<CR>¦ma	|⏎42	n	⏎42⏎¦V
⏎かな x one Why?⏎<d> a 42\"three😀⏎a-b f(a, b) a-b foo_ba|r	2ge¦,¦u	⏎かな x one Why?⏎<d> a 42\"three😀⏎a-b f(a, b) a|-b foo_bar	n	z¦v
"q r"| tx⇥<b> Hello ⏎⏎42⏎f(a, b) two [x]⏎z.z WORLD Hello⏎<b> ⏎(a b)⏎	.¦99X¦99b¦"B99p¦qq99gPq¦@q	"q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r""q r"|tx⇥<b> Hello ⏎⏎42⏎f(a, b) two [x]⏎z.z WORLD Hello⏎<b> ⏎(a b)⏎	n	"q r"¦v
|❤️ twoHello⏎"	<C-r>¦.¦ccab<BS><Esc>¦5.¦.¦u¦10P	a⏎|a⏎"⏎a⏎"⏎a⏎"⏎a⏎"⏎a⏎"⏎a⏎"⏎a⏎"⏎a⏎"⏎a⏎"⏎a⏎"⏎"	n	a⏎"⏎¦V
x 😀 (a b) Why? ⏎Why? `t u` 👍 かな  foo_bar tx⏎naïve foo_bar <i>x y</i> a b⏎don't ' -- ' 42⏎"foo_bar |f(a, b) two	x¦vC<CR><Esc>¦u¦ma¦2T😀¦w¦N	x 😀 (a b) Why? ⏎Why? `t u` 👍 かな  foo_bar tx⏎naïve foo_bar <i>x y</i> a b⏎don't ' -- ' 42⏎"|foo_bar (a, b) two	n	"foo_bar (a, b) two⏎¦V
\" WORLD !? (a b|) 's'⏎one⏎  !?❤️ x⏎... a-b Hello <p>hi</p> 's'  ⏎	u¦u	\" WORLD !? (a b|) 's'⏎one⏎  !?❤️ x⏎... a-b Hello <p>hi</p> 's'  ⏎	n	z¦v
</b> { c } b's' two⏎</b>⇥... naïve foo_bar Hello <d>⏎Stop! one t|wo été \"	4.¦vA<CR><Esc>¦dt日¦v)oi]d¦10r😀¦u¦.¦<CR>	</b> { c } b's' two⏎</b>⇥... naïve foo_bar Hello <d>⏎Stop! one tt⏎|	n	é \"¦v
' " ⏎... <d|>  so.)⏎\"	Ax<Esc>¦sab<BS><Esc>¦v2%T"99ED¦ma¦qqda>Ca<BS><BS>c<Esc>q¦@q¦D¦<lt><lt>	|	n	c¦v
|⏎	Va(y¦<C-r>¦u	|⏎	n	⏎¦V
b -- ( かな !? ⏎'s' naïve été \" foo_|bar⏎b b⏎	5ié<Esc>¦.¦oZ<Esc>¦4X¦c<BS><BS>x<Esc>¦.¦u¦""1>>	b -- ( かな !? ⏎  |'s' naïve été \" foo_éééééééééébaxZ⏎b b⏎	n	a¦v
  [1, [2]]  ⏎⇥⇥" café 42  End.  so.) <d>⏎-|-⏎- </b>été⏎x 日本⏎  <i>x y</i> かな⏎été !? tx 42 x z.z⏎	.¦u¦.¦.¦4c4gEZ<Esc>¦/é<CR>¦oab<BS><Esc>¦v4a(Y	Z⏎|a⏎- </b>été⏎x 日本⏎  <i>x y</i> かな⏎été !? tx 42 x z.z⏎	n	a⏎¦V
⇥⇥"q| r"⏎a ❤️ 👍 don't a  ⏎ `t u`  ⏎ Stop! !? Hello Stop! Hello a⏎!?⏎[1, [2]] Hello⏎  foo_bar ❤️ { c } --⇥!? so.) ⏎	"1yiB¦ma¦<C-r>¦<C-r>¦ciBa<BS><BS>c<Esc>¦.¦<C-r>	⇥⇥"q r"⏎a ❤️ 👍 don't a  ⏎ `t u`  ⏎ Stop! !? Hello Stop! Hello a⏎!?⏎[1, [2]] Hello⏎  foo_bar ❤️ |c} --⇥!? so.) ⏎	n	 c ¦v
かな  z.z"q| r" " a⏎  t ⏎日本 42⏎Why? Why?  </b>	r<CR>¦2Aone<CR>two<Esc>¦2gui)¦N	かな  z.z"q⏎r" " aone⏎twoone⏎tw|o⏎  t ⏎日本 42⏎Why? Why?  </b>	n	z¦v
foo_bar <b|>⇥Stop! <d>⏎	<lt>a(¦diB¦gu2i]	foo_bar <b|>⇥Stop! <d>⏎	n	z¦v
End. [x]⏎'Stop!⏎<p>hi</p> z.z[x]⇥<p>hi</p> 👍 été⏎-- <b> naïve⏎⏎    two so|.)  Why?⏎two don't (a b)	.¦J¦<lt><lt>¦ci}<BS><Esc>¦99Anew <Esc>¦qqgU%vL<lt>q¦5@q	End. [x]⏎'Stop!⏎<p>hi</p> z.z[x]⇥<p>hi</p> 👍 été⏎-- <b> naïve⏎⏎|two so)  Why? two don't (a b)new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new new 	n	.¦v
<d> End. 42 "⏎😀 かな⏎|<b>⏎ ⏎[1, [2]] --  かな⏎( "q r" Why?⇥a-b ... ❤️⏎	v r日¦V2~¦.¦"Add¦mb¦qqci}日本<Esc>X2gpq¦@q¦yl	<d> End. 42 "⏎😀 かな⏎ ⏎日日>⏎日日>⏎|[1, [2]] --  かな⏎( "q r" Why?⇥a-b ... ❤️⏎	n	[¦v
  - [1, [2|]] 👍 😀⏎⏎	f😀¦guu¦1.¦X¦.¦u¦fe	| - [1, [2]] 👍 😀⏎⏎	n	 ¦v
⇥かな[x] ' (⇥one  café⏎👍⏎-- <d> z.z <d> (⏎naïve⏎⏎foo_bar 4|2 a z.z Why?\"⏎	b¦~¦10u	⇥かな[x] ' (⇥one  café⏎👍⏎-- <d> z.z <d> (⏎naïve⏎⏎foo_bar |42 a z.z Why?\"⏎	n	z¦v
👍 z.z  (⏎(|a b)⏎	guis¦J¦;	👍 z.z  (| (a b)⏎	n	z¦v
<p>hi</p>⇥Why? Hello \⏎Hello かな⏎b f(a, b) かな⇥<b>one <i>x y</i>⏎'s'|  three café (a b)	viwi}''2g~¦3r<CR>	⏎|HI</P>⇥wHY? hELLO \⏎hELLO かな⏎B F(A, B) かな⇥<B>ONE <I>X Y</I>⏎'S'  three café (a b)	n	z¦v
⇥foo_bar ❤️ !? [x]⏎|\café a-b don't	F"¦da<lt>¦2u¦qqvf wuq¦@q¦4cipnew <Esc>¦.¦N¦ré	⇥foo_bar ❤️ !? [x]⏎\café a|éb don't	n	z¦v
 | 	o<BS>x<Esc>¦qqyNq¦@q¦99Ione<CR>two<Esc>¦gE¦u	  |x	n	z¦v
\"<|b> { c } --⏎	.¦n¦<C-r>¦~¦5g~~	\"<>| { C } --⏎	n	b¦v
⏎tx 👍 naïve⏎don't⏎[1, [2]] three `t u` café⏎été⏎three ' ❤️|  x t  `t u`⏎	u¦u¦gv¦gv	⏎tx 👍 naïve⏎don't⏎[1, [2]] three `t u` café⏎été⏎three ' ❤️|  x t  `t u`⏎	n	z¦v
😀 ) f(a, b)  <d> 😀⏎日本 ... { c }⏎one onetwo⇥!?⏎WORLD 日本 !? End. か|な </b>⏎Stop!  café Stop!⇥日本 one⇥👍⏎ Hello foo_bar f(a, b) f(a, b) <p>hi</p> `t u`⏎⇥tx don't b	To¦u¦`a¦"Aca`é<Esc>¦J	😀 ) f(a, b)  <d> 😀⏎日本 ... { c }⏎one onetwo⇥!?⏎WORLD 日本 !? End. かな </b>| Stop!  café Stop!⇥日本 one⇥👍⏎ Hello foo_bar f(a, b) f(a, b) <p>hi</p> `t u`⏎⇥tx don't b	n	z¦v
n|aïve ( f(a, b) Hello⏎`t u` b  a Hello ❤️ tx⏎<d> { c }  [1, [2]]  ) Hello	x¦rz¦r ¦g_	n ve ( f(a, b) Hell|o⏎`t u` b  a Hello ❤️ tx⏎<d> { c }  [1, [2]]  ) Hello	n	a¦v
a'⏎z.z⏎"q |r" (a b) \" <d> Why? ...⏎- Why? )⏎t End.⏎42⇥😀 [1, [2]] Stop! ...42⏎( three t)	.¦d'a¦<lt><lt>¦qqv2EV>r<CR>q¦99@q¦i<BS>x<Esc>¦.	a'⏎z.z⏎  ⏎  ⏎   ⏎   ⏎  ⏎   ⏎  ⏎   ⏎  ⏎   ⏎  ⏎  ⏎   ⏎  ⏎  ⏎  ⏎   ⏎  ⏎ |xx⏎          - Why? )⏎t End.⏎42⇥😀 [1, [2]] Stop! ...42⏎( three t)	n	r¦v
  |  --⇥<p>hi</p> { c } \" 😀⏎\"Stop! </b>⏎one かな 😀  </b>Hello so.)⏎かな⏎⇥x⇥a⏎- ( -- Hello a⏎  - Hello⏎	2.¦<C-r>	  |--⇥<p>hi</p> { c } \" 😀⏎\"Stop! </b>⏎one かな 😀  </b>Hello so.)⏎かな⏎⇥x⇥a⏎- ( -- Hello a⏎  - Hello⏎	n	  ¦v
😀⏎two one<b>⏎na|ïve été⇥End.⇥)⏎(a b) End. <b> a-b <i>x y</i>⏎	u¦M¦1M¦.	😀⏎two one<b>⏎|aïve été⇥End.⇥)⏎(a b) End. <b> a-b <i>x y</i>⏎	n	n¦v
b b don't⇥St|op! End. <b>⏎<b> café \" [1, [2]]⏎	mb¦.¦"Bc?two<CR>one<CR>two<Esc>¦Ve<lt>	b b don't⇥Stp! End. <b>⏎ne⏎|two⏎<b> café \" [1, [2]]⏎	n	o¦v
⏎one <i>x y</i>  "q |r" "⏎z.z⏎⇥⇥three WORLD	99u¦k¦"B2D	|z.z⏎⇥⇥three WORLD	n	⏎one <i>x y</i>  "q r" "⏎¦V
... { c } th|ree <d>⏎\" 's'⇥Why?  End. [x] 👍⏎'  ⏎	l¦.¦<C-r>¦c3F"ab<Esc>¦5gu/b<CR>¦"aguv;¦VP	|e⏎\" 's'⇥Why?  End. [x] 👍⏎'  ⏎	n	e¦v
|!?	gUas¦u¦u¦vVTt3D¦2-¦2'a¦""cl(<Esc>	|(	n	!?⏎¦V
|⏎👍 <p>hi</p> [x] ) x <b>⏎<d> <p>hi</p> so.) <d> f(a, b) End.⏎'⏎	.¦n¦{¦p¦1gp¦/b<CR>	zz⏎👍 <p>hi</p> [x] ) x <|b>⏎<d> <p>hi</p> so.) <d> f(a, b) End.⏎'⏎	n	z¦v
café ) 日本⇥café 😀⏎    End. caféa-b|⇥a-b⏎❤️ 😀 (a b) Hello --  42  ⏎	ge¦5cN<Esc>¦gP¦.¦1x	café ) 日本⇥café 😀⏎    End. caféa-zz|⇥a-b⏎❤️ 😀 (a b) Hello --  42  ⏎	n	b¦v
⏎two⏎z.z⏎ ⏎<b>WORLD ( WORLDx <p>hi</p>⏎    |... )⇥\⏎	2u¦gUgU	⏎two⏎z.z⏎ ⏎<b>WORLD ( WORLDx <p>hi</p>⏎    |... )⇥\⏎	n	z¦v
 (a b)  !? ... don't \ Why?⏎Hello |b x⇥a 	qqvrzq¦@q¦1~¦1.	 (a b)  !? ... don't \ Why?⏎Hello Z |x⇥a 	n	z¦v
foo_bar  a 👍⏎two three  WORLD かな ... a⏎- x⇥t Hello a かな café⏎ ⏎😀a caf|é z.z  </b>⏎	qq"_3Xr q¦@q¦3u¦gix<Esc>¦.¦ye¦2@q¦gU?x<CR>	foo_bar  a 👍⏎two three  WORLD かな ... a⏎- |X⇥T HELLO A かな CAFÉ⏎ ⏎ xcafé z.z  </b>⏎	n	xxcafé¦v
    <p>hi</p> ' \"⏎naïve 😀 two WORLD ) x⏎xWORLD⏎`t u`  (⏎Stop!... z|.z  tx "q r"⏎	.¦.¦g~iw¦u¦.¦Sx<Esc>¦<C-r>	    <p>hi</p> ' \"⏎naïve 😀 two WORLD ) x⏎xWORLD⏎`t u`  (⏎|x⏎	n	Stop!... z  tx "q r"⏎¦V
z.z  café ⏎⏎" Why? "q |r"⏎a かな  	"bcTe<Esc>¦c4atone<CR>two<Esc>¦'a¦u	z.z  café ⏎⏎" Why? "q |r"⏎a かな  	n	z¦v
" naïve foo_|bar ❤️ \"⏎WORLD three⇥'s' don't WORLD⏎  { c }⏎- `t u` <p>hi</p>	Cq.<Esc>¦u¦2 ¦c$Z<Esc>¦"23x	" naïve foo_b|a⏎WORLD three⇥'s' don't WORLD⏎  { c }⏎- `t u` <p>hi</p>	n	Z¦v
- x foo_bar " [x]⏎a-b ⏎one⇥|a⏎<i>x y</i>⏎	.¦qqpcw日本<Esc>a(<Esc>q¦@q¦.¦2oq.<Esc>¦<C-r>¦rz¦qq3djJq¦@q¦qq10ci}a<BS><BS>c<Esc>q¦@q	- x foo_bar " [x]⏎a-b ⏎one⇥日本(日本((|c.	n	qz⏎<i>x y</i>⏎⏎¦V
<b> \ ❤️ t かな so.)⏎été End. "⏎  - z.z 😀 --⏎⇥⏎don't⏎"q r" \" a かな <p>hi</p> x⏎-|- two	99J¦gJ¦tt¦ciwé<Esc>¦u¦10'a	<b> \ ❤️ t かな so.)⏎été End. "⏎  - z.z 😀 --⏎⇥⏎don't⏎"q r" \" a かな <p>hi</p> x⏎--| two	n	 ¦v
❤️⏎...  so.)⇥' ...  naïv|e  ⏎été t `t u` WORLD⏎t tx	v*i]Fé"0D¦1rz¦"-caw<Esc>¦Vy¦2u	❤️⏎|été t `t u` WORLD⏎t tx	n	t `t u` WORLD⏎¦V
⇥|⇥❤️⏎	g~is¦"_daW¦p	|z⏎	n	z¦v
t 's' 's' Hello  ⏎f(a, b)⏎⇥⏎{ c } 👍 WORLD <d>  's'⇥Stop!⏎⏎Why? \" été  "q r|"⏎[1, [2]]⇥<i>x y</i> foo_bar ❤️ --⏎	<C-r>¦h¦H¦n¦gJ¦di{¦qq"bxq¦@q	t 's' 's' Hello  f(a, b)⏎⇥⏎{|👍 WORLD <d>  's'⇥Stop!⏎⏎Why? \" été  "q r"⏎[1, [2]]⇥<i>x y</i> foo_bar ❤️ --⏎	n	 ¦v
End. End. <p>hi<|/p> a-b \"⏎👍 ) été "q r" two⏎⇥⏎ <b>⏎ naïve (a b)⏎  - { c }⏎<d>  ' 日本	yy¦gu2a{¦.¦gp¦h¦"1yis¦<lt>i{	End. End. <p>hi<p/> a-b \"⏎👍 ) été "q r" two⏎⇥⏎ <b>⏎ naïve (a b)⏎|- { c }⏎<d>  ' 日本	n	<p>hi<p/> a-b \"⏎👍 ) été "q r" two⏎⇥⏎ <b>⏎ naïve (a b)⏎  - { c }⏎<d>  ' 日本¦v
⏎( f(a, b) \ |'s' 😀 one	p¦.¦vy¦ci(😀<Esc>¦Vap2$x¦"bc<BS>a<BS><BS>c<Esc>¦y0¦.	|cc	n	¦v
<d|> [x]  --⏎{ c }⏎⏎⏎Stop! z.z 日本 "q r"⏎  t⇥so.) Why?⏎" \ </b> 日本 </b> f(a, b)	ma¦.¦S<Esc>¦ma¦4<C-r>¦ma	|⏎{ c }⏎⏎⏎Stop! z.z 日本 "q r"⏎  t⇥so.) Why?⏎" \ </b> 日本 </b> f(a, b)	n	<d [x]  --⏎¦V
Hello WORLD 42⇥"⏎two tx| don't Why? x⏎  	u¦.¦c1abZ<Esc>¦;¦ma¦Y¦4x¦2gJ	Hello WORLD 42⇥"⏎two txt Why? x|  	n	don'¦v
ét|é	dd¦<C-r>¦u¦*¦2x¦v<BS>¦.¦10u	|été	n	é¦v
⇥f(a, b) \"⇥so.) a-b one⏎"q r" `t| u` ' café naïve⏎  Why? WORLD⇥WORLD two	}¦"-gP¦.¦<C-r>¦<C-r>¦O<CR><Esc>¦r😀	⇥f(a, b) \"⇥so.) a-b one⏎"q r" `t u` ' café naïve⏎⏎|⏎  Why? WORLD⇥WORLD twzzo	n	z¦v
three End.⇥tx⏎Hello ..|.⏎⇥Stop! -- t )	gix<Esc>¦p¦.¦D¦v<Esc>	three End.⇥tx⏎Hello ..x|z⏎⇥Stop! -- t )	n	z.¦v
foo_bar " `t u` ) don't <d>⏎    かな x ' f(a, b) [x] WORLD⏎' café⇥|café ( don't three  ⏎!?⏎  a z.z so.)⏎été `t u` <d>[1, [2]] 日本 one⏎	2u¦ma¦gv	foo_bar " `t u` ) don't <d>⏎    かな x ' f(a, b) [x] WORLD⏎' café⇥|café ( don't three  ⏎!?⏎  a z.z so.)⏎été `t u` <d>[1, [2]] 日本 one⏎	n	z¦v
"⏎  <i>x y</i>⇥--⏎(a b) <d> <p>hi</p> foo_|bar⏎	gIab<BS><C-w><Esc>¦.¦.¦"0>t.	"⏎  <i>x y</i>⇥--⏎|(a b) <d> <p>hi</p> foo_bar⏎	n	z¦v
foo_bar End.⏎ a-b x a-|b⇥) ❤️ ⏎	.¦X¦Y¦yy¦y99E	foo_bar End.⏎ a-b x a|⇥) ❤️ ⏎	n	⇥) ❤️ ⏎¦v
⇥⇥a-b  a|-b	iab<BS><Esc>¦Iab<Esc>¦<C-r>¦u¦qqvo"bgJ~q¦@q¦u¦ta¦yit	⇥⇥a-b | aa-b	n	z¦v
  |- 日本  ⏎	1.¦""5ci<lt>日本<Esc>¦mb¦vi>"2gJ¦c<CR>new <Esc>¦u¦.¦u	  | 日本  ⏎	n	-¦v
<d> 👍 [x] café t naïve⏎<i>x y</i> { c } fo|o_bar <i>x y</i> ... don't⏎... foo_bar 's' 42 ...⏎WORLD⏎⇥⏎three⇥[x] été 👍 <d> <p>hi</p>	``¦vv3u¦5ia<BS><BS>c<Esc>¦4d99a<lt>¦99<C-r>¦10u¦1cb<BS>x<Esc>	|d> 👍 [x] café t naïve⏎<i>x y</i> { c } foo_bar <i>x y</i> ... don't⏎... foo_bar 's' 42 ...⏎WORLD⏎⇥⏎three⇥[x] été 👍 <d> <p>hi</p>	n	<¦v
WORLD </|b> ) \"⏎⇥⇥!?⏎-- z.z Why?	2gInew <Esc>¦qq1Jq¦@q¦1caBq.<Esc>¦gv¦<C-r>¦x	new new WORLD </b> ) \" !?|-- z.z Why?	n	 ¦v
<b> so.) -|- !?(	Y¦u¦guip¦cc😀<Esc>¦.¦d|	|😀	n	😀⏎¦V
\| '  かな	gu$¦u¦yy¦"Bd_¦u¦"2guF ¦2gJ¦c;<BS>x<Esc>	| '  かな	n	\¦v
|	qq5Ggue4rzq¦@q¦Vi>d	|	n	⏎¦V
|café	~¦99sa b<Esc>¦ma¦"2d2k¦gv¦gU2_¦10P	Ca aféaféaféaféaféaféaféaféaféaf|éb	n	afé¦v
a ❤️ naïve [1, [2]]|  かな	.¦2D¦u	a ❤️ naïve [1, [2]]|  かな	n	 ¦v
  - ' <i>x y</i>⇥`t u` three  ⏎<p>h|i</p>Hello [1, [2]]	té¦v1,Vp¦u¦ma¦mb¦<C-r>¦.¦u	  - ' <i>x y</i>⇥`t u` three  ⏎|z	n	z⏎¦V
⇥naïve ( WOR|LD⏎don't tx <b>⏎❤️ </b> ❤️⏎	""<lt>k¦.¦u	⇥naïve ( WOR|LD⏎don't tx <b>⏎❤️ </b> ❤️⏎	n	L¦v
⏎\" two `t u` 😀[1, [2]] )⏎  - a so.) <d>one two⏎<i>x y</i> [1,| [2]] )⇥three ⏎a⇥two	gix<Esc>¦2u¦u¦3.¦2X¦v10<CR>3<Esc>¦ca[Z<Del><Esc>¦3oa<BS><BS>c<Esc>	⏎\" two `t u` 😀[1, [2]] )⏎  - a so.) <d>one two⏎<i>x y</i> [1,x [2]] )⇥three ⏎a⇥twocc|c	n	xx¦v
日本⏎⏎⇥[x] WORLD Why? a-b⏎  's' <p>hi</p>  Stop! 42⇥👍 ⏎⏎Why? \"| "q r"  日本\⏎	10rz¦c5j<Esc>¦dW¦gv¦cG日本<Esc>¦W	日本⏎⏎⇥[x] WORLD Why? a-b⏎  's' <p>hi</p>  Stop! 42⇥👍 ⏎⏎日|本	n	⏎¦V
⏎a-b café été  " b⏎ été⏎so.) \" \`t u` "⏎a-b ❤️ Hello "q r"⇥<p>hi</p> b⏎foo_bar⏎don't "q| r" -- f(a, b)⏎	3gE¦.¦u¦99r<CR>	⏎a-b café été  " b⏎ été⏎so.) \" \`t u` "⏎a-b ❤️ Hello "q r"⇥<p>hi</p> b⏎foo_ba|r⏎don't "q r" -- f(a, b)⏎	n	r¦v
| 	c{<CR><Esc>¦.¦qqgui>q¦@q¦vTx2gEEcab<Esc>¦<C-r>¦1<lt>i}¦;¦cB<Esc>	⏎|b	n	a¦v
[x] two⏎so.) 's' !? | ⏎f(a, b) f(a, b) 👍 <b>⇥(a b)	.¦vi>k``r日¦gIone<CR>two<Esc>¦mb¦gu2ge¦"1gu3b¦gIa b<Esc>	a |b[x] two⏎one⏎twoso.) 's' !?日⏎日日日日日日日日日日日日日日日日日日日日>⇥(a b)	n	 ¦v
⇥⇥t|x three⏎	ré¦2+¦gp¦.¦99Ia b<Esc>	⇥⇥té three⏎a ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba |bzz	n	z¦v
WORLD [1, [2]]⏎  `t u` <p>hi</p>one x f(a, b) t|wo  ⏎-- ) 's'⇥WORLD	.¦qq"110cisa<BS><BS>c<Esc>1O<Esc>pq¦@q¦ma	|WORLD [1, [2]]⏎  `t u` <p>hi</p>one x f(a, b) to  ⏎-- ) 's'⇥WORLD⏎c⏎c	n	WORLD [1, [2]]⏎  `t u` <p>hi</p>one x f(a, b) to  ⏎-- ) 's'⇥WORLD⏎c¦v
⇥foo_ba|r⏎	qq4rzvO{<Esc>4Pq¦@q¦v"_Sx<Esc>¦l¦<CR>¦c/zq<CR>ab<BS><Esc>¦;¦/(<CR>	x⏎|	n	z¦v
42été| ❤️⏎"q r" Hello⏎naïve  a WORLD 日本 x⏎"q r"⏎	mb¦gP¦.¦99x¦.¦qqvbT(a`R<CR><Esc>2-q¦1@q¦""4g~N	|⏎⏎"q r" Hello⏎naïve  a WORLD 日本 x⏎"q r"⏎	n	42étéz⏎¦V
⏎ z.z 👍café 👍 <d> )⏎  [x] ' End.⏎b a "⇥"q r" \" </b>⏎`t u` ( a-|b ...⇥' <b>⏎ ⏎<p>hi</p> End. Hello	<C-r>¦gJ	⏎ z.z 👍café 👍 <d> )⏎  [x] ' End.⏎b a "⇥"q r" \" </b>⏎`t u` ( a-b ...⇥' <b>| ⏎<p>hi</p> End. Hello	n	z¦v
(a b) 's' </b> |a⏎⏎  - </b> b t⇥\ f(a, b) Hello	inew <Esc>¦,	(a b) 's' </b> new| a⏎⏎  - </b> b t⇥\ f(a, b) Hello	n	z¦v
    ' ... ' Stop!⏎[x]⏎`t u|` ❤️ <i>x y</i>⏎⏎	gU1F😀¦.	    ' ... ' Stop!⏎[x]⏎`t u| ❤️ <i>x y</i>⏎⏎	n	`¦v
⇥`t u`⏎'s' かなWORLD⏎|"q r" ⏎  - f(a, b)	qq2r<CR>q¦@q¦c3as😀<Esc>¦P	⇥`t u`⏎'s' かなWORLD⏎⏎⏎|" ⏎  - f(a, b)😀	n	" ⏎  - f(a, b)¦v
WORLD z.z⇥-- Hello⏎ f(a, b) c|afé😀 { c }⇥z.z  don't⏎Stop! z.z⏎日本⇥<p>hi</p> tx Why? " WORLD⏎	u¦aZ<Esc>	WORLD z.z⇥-- Hello⏎ f(a, b) ca|Zfé😀 { c }⇥z.z  don't⏎Stop! z.z⏎日本⇥<p>hi</p> tx Why? " WORLD⏎	n	z¦v
- ) (a b) 👍 \" 's' naïve⏎<p>hi</p> a-b Stop! 👍 b⏎Stop!⏎' two [1, [2]] "q r" <i>x |y</i>⏎⏎	.¦x¦"b3C😀<Esc>¦.	- ) (a b) 👍 \" 's' naïve⏎<p>hi</p> a-b Stop! 👍 b⏎Stop!⏎' two [1, [2]] "q r" <i>x |😀	n	/i>⏎⏎¦v
⏎so.) ... z.z [1, [2]] a⏎x⇥b⏎t Hello [1, |[2]]  WORLD⏎three⏎	rz¦qqgUM}99ccab<Esc>q¦@q¦gP	⏎so.) ... z.z [1, [2]] a⏎X⇥B⏎T HELLO [1, Z2]]  WORLD⏎THREE⏎z|B	n	z¦v
f(a, b)⏎ ⏎  !?⏎  - \"  ( <b> </b> |tx⏎⏎	N¦1~¦qqcitx<Esc><CR>c;😀<Esc>q¦@q¦u	f(a, b)⏎ ⏎  !?⏎  - \"  ( <b> </b> T|x⏎⏎	n	x¦v
[1, [2]]⇥かな End. 😀 foo|_barf(a, b)⏎  ⏎	gUiW¦ma¦t"¦10u	[1, [2]]⇥かな End. 😀 |foo_barf(a, b)⏎  ⏎	n	z¦v
\ one 日本 's' |x (⏎<b> `t u` <b>⏎b WORLD b t a-b two⏎ 	u¦|¦u¦J¦.	\ one 日本 's' x ( <b> `t u` <b>| b WORLD b t a-b two⏎ 	n	z¦v
t  End. 😀 's'  ⏎so.)  👍⏎!? 😀 Why?⏎⏎WORLD| \ x  ⏎café⏎été👍 42 z.z	ma¦<C-r>¦,¦yiw	t  End. 😀 's'  ⏎so.)  👍⏎!? 😀 Why?⏎⏎WORLD| \ x  ⏎café⏎été👍 42 z.z	n	 ¦v
f(a, b) <p>hi</p> ( )  \" don't⏎b End.⏎' WORLD ' |<i>x y</i>'s'⏎\" naïve Stop!⏎)⇥( \⇥) !?⇥b⏎[x] Hello Stop! Stop!	D¦r<CR>¦qqr😀vxVN10w3Dq¦@q¦2gp¦u¦t ¦gUat	f(a, b) <p>hi</p> ( )  \" don't⏎b End.⏎ WORL|D '	n	 WORLD '⏎¦V
  \ ❤️two a [x] so.)⏎!? three かな f(a, b)|<b>  ⏎😀 ...⏎<i>x y</i> f(a, b)⇥42⏎- 's'z.z ❤️b⇥かな⏎	.¦gUfa¦mb¦qq1<lt><lt>q¦@q	  \ ❤️two a [x] so.)⏎|!? three かな f(a, b)b>  ⏎😀 ...⏎<i>x y</i> f(a, b)⇥42⏎- 's'z.z ❤️b⇥かな⏎	n	<¦v
\"| one⏎<b>⇥... [x] <p>hi</p>  	<C-r>¦ma¦.	\"|one⏎<b>⇥... [x] <p>hi</p>  	n	 ¦v
WOR|LD⏎foo_bar⏎⏎  - 👍😀 x \"⏎End.naïve `t u` x⏎	r<CR>¦99?b<CR>¦iZ<Esc>¦.¦mb¦4r ¦"_99dd	WOR⏎|D	n	z¦v
two⇥-- [x] foo_bar \ x ⏎👍 !? !?Why?⇥f(a, b)⏎... 's'⏎Hell|o café naïve  ... a "q r"  	5.¦#	two⇥-- [x] foo_bar \ x ⏎👍 !? !?Why?⇥f(a, b)⏎... 's'⏎|Hellé naïve  ... a "q r"  	n	o caf¦v
  o|ne ❤️⏎ '⏎tx one "q r" </b> 's'⏎	u¦N¦u¦.¦capa<BS><BS>c<Esc>¦dap¦qqp/b<CR>caW<BS>x<Esc>q¦1@q	x|c	n	c¦v
Hello  かな naïve日本 Why?⏎👍 \" WORLD three  <b>⏎t ❤️WORLD Stop! |❤️  ⏎    --	3to¦ci(é<Esc>¦v``GtéAone<CR>two<C-r>a<Esc>¦vwasiBgu	Hello  かな naïve日本 Why?⏎👍 \" WORLD three  <b>⏎t ❤️WORLD Stop! ❤️  ⏎    -one⏎tw|o-	n	z¦v
...⏎thr|ee⇥a-b⏎⇥⏎	ma¦N¦u	...⏎thr|ee⇥a-b⏎⇥⏎	n	z¦v
three⏎⏎- " End. don't "q r" { c }⏎かな⏎  - don't  日本| so.)  )  été one⏎ café -- a⏎\ 's' 's'  \ \ 42⏎	cEx<Esc>¦ma¦2u¦mb	three⏎⏎- " End. don't "q r" { c }⏎かな⏎  - don't  日本| so.)  )  été one⏎ café -- a⏎\ 's' 's'  \ \ 42⏎	n	 so.)¦v
⏎"q r" café  z.z " !?two⏎<|b>⏎⏎  👍 👍 { c }	fé¦qqcis<CR><Esc>gUi}q¦2@q¦g~fx	⏎⏎⏎⏎  ⏎|	n	👍 👍 { C }¦v
⇥foo_bar a-b \" a-b x⏎⏎f(a, b)x </b> '⏎f(a, b) ) [x]  ..|. b⏎	gUgU¦ma¦Vw``I<BS><C-w><Esc>¦<C-r>¦dd	|⏎f(a, b)x </b> '⏎F(A, B) ) [X]  ... B⏎	n	⇥foo_bar a-b \" a-b x⏎¦V
<b> <i>x y</i> x t été⏎f(a, b) WORLD⏎  ) " Why?  (a |b) ⏎  ⏎tx WORLD⇥two⏎<d> x⏎	c1Bé<Esc>¦V/t<CR>cx<Esc>¦vB?é<CR>Aab<BS><Esc>	<b> <i>x y</i> x t été⏎f(a, b) WORLD⏎|ax⏎<d> x⏎	n	  ) " Why?  éb) ⏎  ⏎tx WORLD⇥two⏎¦V
(  日本⏎so.)⏎42 { c } )⏎Stop! 👍⇥( a 4|2  { c }  ⏎⇥⇥tx so.) [1, [2]]⏎End. (a b) (a b) 's' x	ciWa b<Esc>¦j¦g~~¦ma¦qqg~a}Dq¦2@q	(  日本⏎so.)⏎42 { c } )⏎Stop! 👍⇥( a a b  { c }  ⏎⇥|⇥⏎End. (a b) (a b) 's' x	n	TX SO.) [1, [2]]¦v
日本 ... ❤️ WORLD 4|2	u¦cc<BS><C-r>a<Esc>¦n¦J¦ma¦v99ab1i`"_gU	|	n	日本 ... ❤️ WORLD 42⏎¦V
⏎⏎😀 Hello⏎naïve one 😀b ...⏎WORLD "q r" ' so.) "|q r" \"⏎<p>hi</p>	ma¦gvd¦1cc<Esc>¦2.¦u¦u¦gJ¦?b<CR>	⏎⏎😀 Hello⏎naïve one 😀|b ...⏎WORLD "q r" ' so.) "q r" \"<p>hi</p>	n	⏎<p>hi</p>⏎¦V
    |naïve Hello ❤️ 👍⏎z.z⏎so.)⏎  ⏎don't don't <b>日本 ' <i>x y</i>⏎⇥a don't  😀  `t u` a⏎	r😀¦qqv3ftGx2Rnew <Esc>$q¦@q¦.¦99yy¦.¦ma	   new newnew new| 	n	 ¦v
⏎⇥Why? [1, [2]]⏎s|o.)⏎  - (a b) tx⏎"  three👍⏎	Y¦4.¦.¦gv	⏎⇥Why? [1, [2]]⏎|⏎  - (a b) tx⏎"  three👍⏎	n	s¦v
👍 !? 's' \"⏎x (a b) かな "q r" <p>hi</p> 😀⏎{ c } f(a, b) ⏎\" [x]  |Hello { c }⏎⇥⇥... naïve  [x] Stop! ' !?	dd¦4gIx<Esc>¦.¦qqxq¦@q¦v"-<Esc>¦99.	👍 !? 's' \"⏎x (a b) かな "q r" <p>hi</p> 😀⏎{ c } f(a, b) ⏎xx|x	n	xxx⇥⇥... naïve  [x] Stop! ' !?¦v
  f(a, b)⏎[x] ⏎... ( (a b) W|ORLD  tx !?	yy¦gJ¦.¦g~~	  f(a, b)⏎[x] ⏎|... ( (A B) wrld  TX !?	n	O¦v
-- ❤️ été \" --⏎⇥⇥!? x !? a-b [x] a-b ⏎[x] ... foo_bar a-b End. (a |b)⏎  so.) \ two z.z⏎so.) { c } \	u¦mb¦.¦.¦<C-r>¦.¦"02dd	-- ❤️ été \" --⏎⇥⇥!? x !? a-b [x] a-b ⏎|so.) { c } \	n	[x] ... foo_bar a-b End. (a⏎  so.) \ two z.z⏎¦V
|⏎	"-x¦''¦<C-r>¦gu2N	|⏎	n	z¦v
x ' Hello WORLD x⏎WO|RLDz.z two </b>	<C-r>¦"0Y	x ' Hello WORLD x⏎WO|RLDz.z two </b>	n	WORLDz.z two </b>⏎¦V
  </b>⏎  one⇥[1, [2]]  ⏎⇥かな 😀⇥don't Stop!two⏎42 tx⏎Stop! |\"	x¦.¦<C-r>¦v99ip¦qqv5''{4/(<CR>xDq¦@q¦5r ¦u	|⏎  one⇥[1, [2]]  ⏎⇥かな 😀⇥don't Stop!two⏎42 tx⏎Stop! 	n	 </b>¦v
😀⏎⏎|⏎Hello⏎café a⇥[x] --⏎<i>x y</i>⏎so.) (a b)  ' t '	99.¦p¦.¦u¦u	😀⏎⏎|⏎Hello⏎café a⇥[x] --⏎<i>x y</i>⏎so.) (a b)  ' t '	n	z¦v
<d> (a b)⇥thr|ee⏎two  👍	ca>é<Esc>¦x¦gU99i"¦99cf"ab<Esc>¦4.¦"-3Sé<Esc>¦2.¦r<CR>	⏎|	n	<d> (a b)⇥threbbbbb⏎two  👍⏎¦V
"q r" 😀 \ two⏎42 ..|. ⏎- \" naïve 👍</b>⏎[x] ...  ⏎naïve⏎ ❤️⏎(  42 <p>hi</p>  	ma¦<C-r>¦v3jy	"q r" 😀 \ two⏎42 ..|. ⏎- \" naïve 👍</b>⏎[x] ...  ⏎naïve⏎ ❤️⏎(  42 <p>hi</p>  	n	. ⏎- \" naïve 👍</b>⏎[x] ...  ⏎naïve⏎¦v
⇥⏎b three (a| b)	99.¦mb¦X¦qqc5geé<Esc>q¦@q	|é	n	⇥⏎b three a¦v
!?⏎⏎かな two ) <d>  ⏎foo_bar !? 👍⏎  (⇥<i>x y</i> " don't⏎</|b> かな  -- one  so.)⏎⏎	B¦VvR<Esc>¦u¦3.¦gu1ab	!?⏎⏎かな two ) <d>  ⏎foo_bar !? 👍⏎  (⇥<i>x y</i> " don't⏎|⏎⏎	n	</b> かな  -- one  so.)⏎¦V
⏎  - three " x 42⇥three⏎Hello  so.) "q r" ) one⏎été 👍⏎z.z (a b) 42 WORLD <d> <i>x y</i>⏎⏎|[x] one⏎	dVa}¦10gui]¦mb	⏎  - three " x 42⇥three⏎Hello  so.) "q r" ) one⏎été 👍⏎z.z (a b) 42 WORLD <d> <i>x y</i>⏎⏎|[x] one⏎	n	z¦v
😀Hello⏎b ' f(a, b)  [1, [2]]| \ 日本⏎Stop!two Hello⏎	vb'aa<lt>C<BS><Esc>¦.¦2>_¦2c99''x<Esc>¦10?t<CR>¦`a¦.	|x⏎	n	x⏎  Stop!two Hello⏎¦V
two ❤️⏎  - 👍 <d> !? <b> <p>hi</p> so.)  ⏎don't|  ... [x]⏎😀⇥End.⏎	t.¦2dd¦"1dM¦4P¦2Cab<Esc>¦veVCab<BS><Esc>¦99.¦c10i<lt>a<BS><BS>c<Esc>	|c⏎  - 👍 <d> !? <b> <p>hi</p> so.)  ⏎⏎  - 👍 <d> !? <b> <p>hi</p> so.)  ⏎⏎two ❤️	n	a⏎⏎¦V
.|..	qqgu2Wq¦3@q¦99g~a<lt>¦c2a"new <Esc>¦.¦.¦<C-r>	..|.	n	z¦v
!?⏎Hello ) )⏎</b> [x]  😀 a-b⏎so.) a s|o.)⏎	qqgue10ix<Esc>AZ<Esc>q¦@q¦l¦c`a(<Esc>¦99dit	!?⏎Hello ) )⏎</b> [x]  😀 a-b⏎so.) |a sxxxxxxxxxxo.)xxxxxxxxxxzZ⏎	n	z¦v
|f(a, b) a-b <p>hi</p> [1, [2]] a-b <p>hi</p>⏎	<C-r>¦vd¦99gJ¦"aca"<CR><Esc>¦ma	(a, b) a-b <p>hi</p> [1, [2]] a-b <p>hi</p|>	n	f¦v
don't⏎tx t|wo⏎  42 😀 	cca b<Esc>¦`a	don't⏎a |b⏎  42 😀 	n	tx two⏎¦V
!? one  [1, [2]] WORLD⏎End.| a-b⏎'s'⇥z.z⏎a <i>x y</i>⏎ <d> "q r"⏎`t u`two WORLD don't	99.¦dap¦oa b<Esc>¦u	|	n	!? one  [1, [2]] WORLD⏎End.⏎'s'⇥z.z⏎a <i>x y</i>⏎ <d> "q r"⏎`t u`two WORLD don't⏎¦V
 " <i>|x y</i>⇥</b> ...⏎	99X¦Cé<Esc>¦2.¦u¦4|	|é⏎	n	é⏎¦v
Hello⇥Why? End.café  ⏎⏎  café  's' x na|ïve \⇥End.⏎	qqy4_q¦@q¦.¦3.	Hello⇥Why? End.café  ⏎⏎  café  's' x na|\⇥End.⏎	n	ve ¦v
 <b> -- </b>" WORLD WORLD⏎  ⏎- <d> -- ❤️| z.z tx  42⏎\" Hello x⏎	V1*<lt>¦D¦cT a b<C-u><Esc>¦99gE	| <b> -- </b>" WORLD WORLD⏎  ⏎⏎\" Hello x⏎	n	- <d> -- ❤️ z.z tx  42¦v
|	ré¦qqoZ<Esc>D2g~2''q¦5@q¦1gp¦.¦gUgU	⏎⏎⏎⏎⏎|ZZ⏎	n	Z¦v
{ c } don't </b>⏎)</b> don't⏎\" a { c } t  ⏎"q r"<i>x| y</i> Why? `t u` [1, [2]] 's'⏎Why? tx b 👍	Ca b<Esc>¦.¦.¦qq2Dq¦@q¦gP¦V3D¦ca"a b<C-u><Esc>	{ c } don't </b>⏎)</b> don't⏎\" a { c } t  ⏎|<i>xa a ab	n	"q r"¦v
 foo_bar do|n't ⏎	<C-r>¦rz¦.¦gv¦1<C-r>¦3u¦10e¦.	 foo_bar don't ⏎|	n	z¦v
WORLD [1|, [2]]  '⏎<b>⏎t ( { c } Stop!⇥\" \"⏎	x¦3;¦<C-r>	WORLD [1| [2]]  '⏎<b>⏎t ( { c } Stop!⇥\" \"⏎	n	,¦v
  - 😀 ❤️ {| c }⏎⏎(a b) ... tx a-b⏎  a t	qq''q¦4@q¦5u¦v1f "-Y¦gUgg	|  - 😀 ❤️ { C }⏎⏎(a b) ... tx a-b⏎  a t	n	  - 😀 ❤️ { c }⏎¦V
 [x] tx </b>⏎b⏎été " a <i>x y</i> x "  ⏎b Hello |\"  don't café <p>hi</p> 	gUi'¦dW¦.¦c3tx(<Esc>¦.¦~¦J¦u	[|x] tx </b>⏎b⏎été " a <i>x y</i> x "  ⏎b Hello café <p>hi</p> 	n	 ¦v
 ⏎f|(a, b) 日本 <p>hi</p>  --  !? Stop!⏎foo_bar 👍 { c } \ b ⏎	vl3J¦2u¦ma¦.¦J¦qqox<Esc>gIé<Esc>"-5ddq¦@q¦ma	 ⏎f(a, b) 日本 <p>hi</p>  --  !? Stop! foo_bar 👍 { c } \ b ⏎éx⏎|éx	n	z¦v
 ⏎) 42⇥|{ c } a-b 😀⏎WORLD f(a, b)⏎(a b)⏎⏎<b> 日本⇥日本 !?	gIa b<Esc>¦>'a¦gIq.<Esc>¦"ASé<Esc>	 ⏎|é⏎WORLD f(a, b)⏎(a b)⏎⏎<b> 日本⇥日本 !?	n	q.a b) 42⇥{ c } a-b 😀⏎¦V
été o|netwo [1, [2]]⏎t--	Iq.<Esc>¦D¦x¦J¦4x	|	n	t--¦v
    "q r"<i>x y</i> [1,| [2]]⏎  - (a b) ❤️ t !? !?x	1yy¦ma¦.¦u	    "q r"<i>x y</i> [1,| [2]]⏎  - (a b) ❤️ t !? !?x	n	 ¦v
foo_bar two ... (a b)  ⏎⏎⏎<i>x y</i> </b> f(a, b) tx⏎⏎t [x] WORLD End. <p>hi</p>⏎- Hell|o⏎	ma¦.	foo_bar two ... (a b)  ⏎⏎⏎<i>x y</i> </b> f(a, b) tx⏎⏎t [x] WORLD End. <p>hi</p>⏎- Hel|l⏎	n	o¦v
⏎(⏎\" z.z )  foo_bar naïve|two⏎⇥⇥z.z ... so.)  HelloWhy?⏎three two tx <d>  ) tx  ⏎ ⏎	ca>new <Esc>¦.¦<C-r>¦2u¦u	⏎(⏎\" z.z )  foo_bar naïvetwo⏎⇥⇥z.z ... so.)  HelloWhy?⏎three two tx |<d>  ) tx  ⏎ ⏎	n	<d>¦v
  - one "q |r"  don't 's' かな ⏎⏎	gU^¦.¦gv	  |- ONE "Q r"  don't 's' かな ⏎⏎	n	z¦v
(a| b)  [1, [2]] 's' { c } WORLD	,¦c4la<BS><BS>c<Esc>¦.¦.¦gvd¦<C-r>¦ma¦10.	|c c } WORLD	n	c2]] 's' {¦v
foo_bar かな z.z don't⏎Why?⇥日本 so.)⏎<b> -- tx <p|>hi</p>  a-b  don't⏎t a-bWhy?⏎⏎a-b Why?⇥<d>⏎	10.¦<lt>Fa¦4.¦10g~j¦ma	foo_bar かな z.z don't⏎Why?⇥日本 so.)⏎<B> -- TX <P|DON'T⏎T A-BwHY?⏎⏎A-B wHY?⇥<D>⏎	n	-b  ¦v
Hello⏎|--⇥Stop! x 日本 a Why? ⏎	.¦ma¦gU10gE¦>5i"¦2di<lt>¦u¦2oq.<Esc>¦5u	Hello⏎|--⇥Stop! x 日本 a Why? ⏎	n	-¦v
|⏎Hello [x] don't Why? ...	mb¦ma¦qq10DV2d<lt>``q¦@q¦v>¦99ckab<BS><Esc>	|	n	⏎Hello [x] don't Why? ...⏎¦V
two a </b>| WORLD⏎<b> 👍 one  ⏎\⇥--⏎( { c } !? " { c }	mb¦.¦Iab<Esc>¦gE¦g_¦ma¦di]¦yy	abtwo a </b>WORL|D⏎<b> 👍 one  ⏎\⇥--⏎( { c } !? " { c }	n	abtwo a </b>WORLD⏎¦V
  [x] tx⏎  - [x] foo_bar a-b z.z  |<d>⏎⏎	cipx<Esc>¦'a¦2/日<CR>¦u¦V1G?t<CR>p	  |[x] tx⏎  - [x] foo_bar a-b z.z  <d>⏎⏎	n	  [x] tx⏎  - [x] foo_bar a-b z.z  <d>⏎¦V
<b> H|ello 日本\⏎naïve a <b>⏎	ma¦.¦gv¦qqC<Esc>q¦4@q¦gE	|<⏎naïve a <b>⏎	n	b¦v
<p>hi</p> </b>' d|on't⏎a-b <d>⏎	vJ¦ma¦3ré¦<C-r>	<p>hi</p> </b>' don'téé|éb <d>⏎	n	z¦v
⇥⇥café one a |) WORLD  ⏎⏎⏎⇥⇥three two⏎naïve " <b>⏎	.¦VIZ<C-r>"<Esc>¦10u	⇥⇥café one a |) WORLD  ⏎⏎⏎⇥⇥three two⏎naïve " <b>⏎	n	)¦v
<b> " "q r" (⏎    <b> \ \" b b 👍  ⏎so.) <p>hi</p> 日本 so.) WORL|D WORLD ⏎日本  ⏎'s' ❤️ ⏎ don't \"	u¦<lt>2h¦gIone<CR>two<Esc>¦Vc<BS>x<Esc>¦,	<b> " "q r" (⏎    <b> \ \" b b 👍  ⏎one|x⏎日本  ⏎'s' ❤️ ⏎ don't \"	n	twoso.) <p>hi</p> 日本 so.) WORLD WORLD ⏎¦V
!? a⇥... café かな ❤️⏎!?  été foo_bar b⏎<d> Stop! [x] ...  f(a, b) 😀  ⏎日本 </b> WORLD⇥42⇥three \"⏎café  Why?  ⏎    !? '⏎naïve  naïve f(a, b|)⇥don't naïve [x]	vOa]nP¦u¦.¦.¦V~¦Y¦<C-r>¦5O<BS>x<Esc>	!? a⇥... café かな ❤️⏎!?  été foo_bar b⏎<d> Stop! [x] ...  f(a, b) 😀  ⏎日本 </b> WORLD⇥42⇥three \"⏎café  Why?  ⏎    !? 'xxxx|x⏎NAÏVE  NAÏVE F(A, B)⇥DON'T NAÏVE	n	NAÏVE  NAÏVE F(A, B)⇥DON'T NAÏVE⏎¦V
b <p>hi</p|> ) x⇥( ...⏎b⏎"q r" \" WORLD 😀 WORLD⏎⇥⇥a-b ⏎-- été WORLD tx⏎<b> Stop!⏎	u¦u¦ceab<BS><Esc>¦vgE2f😀a>J¦99gE¦.¦guj	b <p>hi</pa x⇥( ... b| "q r" \" world 😀 world⏎⇥⇥a-b ⏎-- été WORLD tx⏎<b> Stop!⏎	n	> )¦v
so.)⏎three tx⇥Why?  ⏎ W|ORLD	ca(Z<Esc>¦2gI😀<Esc>¦d/b<CR>¦P¦10X	so.)⏎three tx⇥Why?  ⏎|z😀 WORLD	n	😀¦v
\"⇥'s' かな </b> !? '⏎"q r" かな tx ( Hello "q r" ⏎⇥Stop! ... naïve café 👍⏎"q r" ' Stop!⏎  - <i>x y</i|> ... End. 's' café Stop!	ma¦5B¦<lt>2e¦mb	\"⇥'s' かな </b> !? '⏎"q r" かな tx ( Hello "q r" ⏎⇥Stop! ... naïve café 👍⏎|"q r" ' Stop!⏎  - <i>x y</i> ... End. 's' café Stop!	n	z¦v
x⇥' 👍so.|)	1~¦"02da`	x⇥' 👍so.|)	n	z¦v
⏎⏎one foo_bar \" ...⇥|WORLD so.)  ⏎t⏎	qqgpdHEq¦@q¦ma	|	n	t⏎⏎⏎⏎one foo_bar \" ...⇥WzORLD so.)  ⏎¦V
" </b|> <d> 's' ...	;¦X¦r<CR>¦,¦u	" </|> <d> 's' ...	n	b¦v
don't| WORLD ⏎	V99b2gEa"3x¦.¦gU`a¦`a¦<C-r>¦99V`agEgU	|	n	⏎¦V
{ c } f(a, b) 42⏎H|ello ⏎  - café かな x a-b⏎⏎so.) かな 's' Why? ...<d>⏎ <i>x y</i> WORLD t \⇥f(a, b)⏎été \"⇥Why?⏎	1u¦10<C-r>¦2u¦5I<Esc>¦VasA<BS>x<Esc>¦R<CR><Esc>	{ c } f(a, b) 42⏎Hello ⏎  - café かな x a-⏎|x⏎⏎so.) かな 's' Why? ...<d>⏎ <i>x y</i> WORLD t \⇥f(a, b)⏎été \"⇥Why?⏎	n	z¦v
 three 😀 t⇥café"q r"⏎⏎foo_ba|r </b>⏎a-b⇥été⏎" three⏎42 👍⏎<d> WORLD three 日本{ c }three	u¦<lt>W	 three 😀 t⇥café"q r"⏎⏎|foo_bar </b>⏎a-b⇥été⏎" three⏎42 👍⏎<d> WORLD three 日本{ c }three	n	z¦v
⏎⏎WORLD 👍 b Why? !|? a-b⏎	<lt>j¦mb¦ma¦5P¦ma¦qqxpa<BS><Esc>q¦@q¦1p	⏎⏎zzzzO|WRLD 👍 b Why? !? a-b⏎	n	W¦v
t⏎ f(a, b) ... 日本 ⏎日|本 (⇥b⏎⇥⇥one so.) 😀 t 日本  `t u`	d4ge¦<BS>¦.¦u¦ctbab<BS><Esc>¦M	t⏎ |ab⏎⇥⇥one so.) 😀 t 日本  `t u`	n	f(a,  (⇥¦v
été  été42 Hello "⏎"' t  ⏎b [1, [2]|] don't Why?⏎  <p>hi</p> !?a { c } <i>x y</i>⏎[1, [2]]	4c2fx<Esc>¦`a	été  été42 Hello "⏎"' t  ⏎b [1, [2]|] don't Why?⏎  <p>hi</p> !?a { c } <i>x y</i>⏎[1, [2]]	n	z¦v
|f(a, b) (⏎café 42 foo_bar "⏎⏎⇥End. one⏎Why?  t three	3vT日10-3abp¦g~'a¦ré¦qqJvxguNq¦@q¦d?two<CR>¦<lt>i'	é, b) (café 42 foo_bar| ⏎⇥End. one⏎Why?  t three	n	"¦v
a-b[1, [2]] 👍 two⇥Wh|y? <b>⏎Why? 日本	sZ<Esc>¦.¦<C-r>	a-b[1, [2]] 👍 two⇥Wh|Z? <b>⏎Why? 日本	n	Z¦v
<p>hi</p> tx threetx '⏎|Why? three'⏎three</b>  End. ❤️ don't (a b)	<C-r>¦qq4d`avBfésab<BS><Esc>cc<Esc>q¦@q¦va<lt>/o<CR>Ia<BS><BS>c<Esc>¦"ac`aa b<C-u><Esc>¦10a<Esc>¦u¦.	c|three</b>  End. ❤️ don't (a b)	n	<p>hi</p> tx threetx ahy? three'⏎¦V
  -| 日本 End. x one <i>x y</i> three  ⏎⏎⇥⇥a foo_bar don't \ Why?<i>x y</i>⏎x 👍⇥t  "q r" ⏎	u¦2.¦.¦2~¦qqA<BS><Esc>sab<Esc>q¦99@q¦Cnew <Esc>	  -eNd. x one <i>x y</i> threeanew| ⏎⏎⇥⇥a foo_bar don't \ Why?<i>x y</i>⏎x 👍⇥t  "q r" ⏎	n	b¦v
... tx⏎|	qqx"1g~,q¦@q¦u	... tx⏎|	n	z¦v
one Stop!Stop! t  ⏎'s'⏎  - f|oo_bar so.) a-b WORLD⏎(a b) !? !? z.z z.z 😀⏎	<lt>i)¦g~~¦gix<Esc>¦ma¦d5i"¦10gp	one Stop!Stop! t  ⏎'s'⏎  xzzzzzzzzzz|- FOO_BAR SO.) A-B world⏎(a b) !? !? z.z z.z 😀⏎	n	z¦v
⏎日本 t⏎    tx (a b)⏎tx ...⏎t  `t u|` \" 👍 👍 one⏎a-b three 42  ⏎❤️ x  ⏎	vF日hg~¦2gJ¦.¦4>''	|⏎  日本 t⏎      tx (a b)⏎  tx ...⏎  t  `t U` \" 👍 👍 onea-b three 42  ❤️ x  ⏎	n	z¦v
t⇥two  😀 [x] <i>x y</i>⏎one { c } t two Why?|  --⏎" one⏎naïve 42⏎    foo_bar 42  \"	v"Ag~¦'a¦r😀	t⇥two  😀 [x] <i>x y</i>⏎one { c } t two Why?|😀 --⏎" one⏎naïve 42⏎    foo_bar 42  \"	n	z¦v
" 😀 <|/b> [1, [2]] { c } 日本	u¦.¦2<lt>i}¦mb¦.	" 😀 <|> [1, [2]] { c } 日本	n	b¦v
tx End. ⏎'s'|⇥👍 don't `t u`⏎	J¦10g~~¦u¦5u¦.¦J	tx End. ⏎'s'⇥👍 don't `t u|`	n	z¦v
|)	mb¦c``x<Esc>¦ma¦qqgU?t<CR><lt>a[q¦@q¦3.¦gua'	|xx)	n	z¦v
⏎⏎"q r"  x⏎' End.`t u|`<i>x y</i> b⏎⏎(a b) naïve " a-b !?⏎	;¦ma¦2.¦4X¦u¦`a¦vR😀<Esc>	⏎⏎"q r"  x⏎|😀⏎⏎(a b) naïve " a-b !?⏎	n	' End.`t ui>x y</i> b⏎¦V
|	N¦u¦4aone<CR>two<Esc>¦<C-r>¦5x¦2c4Teab<Esc>¦qq4g~~pq¦3@q	one⏎twoone⏎twoone⏎twoone⏎twb|o	n	o¦v
</b|>  `t u` Why? one  f(a, b)⏎naïve ⏎café '⇥café⏎f(a, b)⏎a café	dFa¦qq1vgJq¦10@q¦qq2<lt>aBq¦5@q¦gE	</b>  `t u` Why? one  f(a, b)naïve café '⇥caféf(a|, b)a café	n	z¦v
"""#
