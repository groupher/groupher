/** 将主题透明度百分比转换为 CSS 的 0–1 范围。 */
export const toCssOpacity = (opacity = 100): number => {
  const percent = Number(opacity)

  if (Number.isNaN(percent)) return 1

  return Math.min(Math.max(percent, 0), 100) / 100
}
