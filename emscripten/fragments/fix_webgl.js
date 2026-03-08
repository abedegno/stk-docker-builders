/* REPLACE
GLctx\.getAttachedShaders\(program\)
*/
(GLctx.getAttachedShaders(program) || [])

/* REPLACE
GL\.preDrawHandleClientVertexAttribBindings\(count\)
*/
try { GL.preDrawHandleClientVertexAttribBindings(count); } catch(e) {}

