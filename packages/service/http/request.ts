/** GET 与 HEAD 不读取请求体，其余方法保持原始字节。 */
export const requestBody = async (request: Request): Promise<ArrayBuffer | undefined> => {
  if (request.method === 'GET' || request.method === 'HEAD') return undefined
  return request.arrayBuffer()
}
