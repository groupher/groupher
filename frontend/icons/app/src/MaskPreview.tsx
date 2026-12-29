export default function MaskPreview({ url, pixels }: { url: string; pixels: number }) {
  return (
    <span
      className='mask-preview'
      aria-hidden='true'
      style={{
        maskImage: `url(${JSON.stringify(url)})`,
        width: pixels,
        height: pixels,
      }}
    />
  )
}
