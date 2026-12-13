/// 播放畫面點按（非按鈕位置）的統一規則，三個播放面共用
/// （豎屏、橫屏、內嵌 PlayerSurface）：
///
/// - 控制列隱藏時點按：只顯示控制列，不切換暫停／播放。
///   使用者想拖動進度條時，先點按喚出控制列，播放不會被打斷。
/// - 控制列顯示時點按：切換暫停／播放，控制列保持顯示並
///   重置自動隱藏計時（由各播放面在執行後處理）。
/// - 已暫停時各播放面的控制列都保持顯示，所以點按即恢復播放。
enum PlayerTapAction { showControls, togglePlayback }

PlayerTapAction playerTapAction({required bool controlsVisible}) =>
    controlsVisible
    ? PlayerTapAction.togglePlayback
    : PlayerTapAction.showControls;
