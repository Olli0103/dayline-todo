/// What the probe of a `WholeWordsChipLabel` measured: whether every word of `value` fits
/// the chip's line. It carries the value, so a new value is reported even when the answer
/// is the same.
///
/// The label keeps the last measurement and reads it only for the value it was made for
/// (``wordsFit(_:for:)``). A value that has not been measured yet is set without
/// hyphenation and measured, as a fresh label is. Before, the label kept a flag that a
/// change of the value reset; when the measurement of the new value arrived before that
/// reset, the reset won, and a word wider than the line stayed cut without a hyphen
/// ("Verlasse / n:") until the task was reopened (issue #399).
struct ChipWordsFit: Equatable, Sendable {
    let value: String
    let fits: Bool

    /// Whether a label showing `value` sets it without hyphenation: `true` until
    /// `measured` says a word of this very value is wider than the line.
    static func wordsFit(_ measured: ChipWordsFit?, for value: String) -> Bool {
        guard let measured, measured.value == value else { return true }
        return measured.fits
    }
}
