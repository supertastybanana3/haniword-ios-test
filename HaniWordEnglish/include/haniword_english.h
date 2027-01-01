// HaniWord の英字の打ち分け (Rust、HaniWordEnglish/src/ffi.rs) を呼ぶ C の関数。文字列はみな UTF-8。
#ifndef HANIWORD_ENGLISH_H
#define HANIWORD_ENGLISH_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

// 表の置き場 (拡張の bundle の中) と、学習を書く置き場 (NULL なら書かない) を渡し、裏で表を読み始める
void hw_english_init(const char *resource_dir, const char *data_dir, bool enabled);
// 表を読み終えたか
bool hw_english_ready(void);
// 入力を始めるときに、キャレットの前の文字列を渡す (読めなければ NULL)
void hw_english_begin(const char *text_before, bool reached_start);
// 打った文字の列からの組み立て方。NULL = 入れ直さない。頭の行は "english=0|1"、続く行は "D" (そのまま) か "R" (ローマ字かな変換) の後ろに字。
// 返り値は hw_english_free で放す
char *hw_english_plan(const char *typed, bool finishing, bool english_active);
// 次候補 (Space) を押して打ち終えるときの組み立て方 (Windows 版の Convert のときの決まりに当たるときだけ。ほかは NULL)
char *hw_english_finish_plan(const char *typed, bool english_active, bool pending_latin_end);
// BackSpace のあとに打った文字の列のうち残すバイト数。-1 なら以後この入力では判定しない
ssize_t hw_english_backspace(const char *typed, bool english_active);
// 確定したとき。reading は確定の前の入力中の字 (NULL ならローマ字の打ち方を数えない)、english_active は英字に決まった所があったか
void hw_english_did_commit(const char *typed, const char *committed, const char *reading, bool english_active, bool explicit_latin, bool learn, bool spaced);
// 空白 (次候補) を押したとき、確定して半角の空白を入れるか (英字だけを打っている。typed が NULL なら打った列が使えない)
bool hw_english_only_at_boundary(const char *reading, const char *typed);
// ん を nn と打つ人か (覚えた打ち方から。n 1 つで終えた Enter を n のまま確定するか)
bool hw_english_types_nn(void);
// 打った列をローマ字として読んだかな (英字になった所のかな・カタカナの候補)。読めなければ NULL。hw_english_free で放す
char *hw_english_kana_form(const char *typed);
// 英字の語が、英単語の表・社名と製品名の表・文脈の表・覚えた英字の語のどれかにあるか
bool hw_english_known_word(const char *word);
// 打ち終えの区切りで空白を入れて確定した text (打った列 raw) を「取り消す」で戻すとき、この IME の間は分けない英字の並び (1 行に 1 つ)。無ければ NULL。hw_english_free で放す
char *hw_english_spaced_phrase_runs(const char *text, const char *raw);
// 空白を入れた英語の句・製品名を「取り消す」で戻した。この IME の間は同じ並びを分けない
void hw_english_decline_phrase(const char *run);
// iPad の日本語の面・数字と記号の面のキーで打った字の形 (! → ！、( → ( など。設定 fullwidth_symbols に従う)。返り値は hw_english_free で放す
char *hw_english_key_symbol_form(const char *text);
// 候補を選んでいるときに数字を打ったら、確定せずに入力に戻して読みの最後の 。、 を小数点・桁区切りに直すか (char_before は入力を始めたときのキャレットの直前の字、無ければ 0)
bool hw_english_number_continues(const char *reading, uint32_t char_before);
// 上付き・下付き (^ _): 入力を始めるとき・終えたときに状態を消す
void hw_script_reset(void);
// 1 字 (code) を上付き・下付きとして入れるか。NULL ならふつうに入れる。"M"+記号 / "R"+戻す英字+タブ+字 / "I"+字 / "0" / "V"+字。hw_english_free で放す
char *hw_script_input(uint32_t code, const char *reading, const char *typed);
// 今の入力欄が覚えない欄か (真のあいだは英字の打ち分けの学習をファイルに書かない)
void hw_english_set_private_field(bool on);
// 入力欄が変わった
void hw_english_forget_context(void);
void hw_english_free(char *p);

// 日本語に混ぜて打った韓国語・中国語 (アプリの中の試し書きの画面でだけオン)。オンにすると裏で表を読み始める
void hw_lanes_set(bool korean, bool chinese);
// hw_english_plan の代わりの組み立て方。行の後ろに "L"+範囲があるか+タブ+候補を入れる場所、"Z"+使うバイト数+タブ+候補。NULL なら hw_english_* を呼ぶ。hw_english_free で放す
char *hw_lanes_plan(const char *typed, bool finishing, bool english_active);
// BackSpace のあとに打った文字の列のうち残すバイト数。-2 なら hw_english_backspace を呼ぶ
ssize_t hw_lanes_backspace(const char *typed);

#ifdef __cplusplus
}
#endif

#endif
