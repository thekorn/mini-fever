const canvas = document.querySelector('canvas');
const title = document.querySelector('main');
const start = document.querySelector('button');
const status = document.querySelector('[role=status]');
const width = 1280, height = 720;

function renderer(gl) {
    const program = gl.createProgram();
    function shader(type, source) {
        const part = gl.createShader(type);
        gl.shaderSource(part, source);
        gl.compileShader(part);
        if (!gl.getShaderParameter(part, gl.COMPILE_STATUS)) throw Error(gl.getShaderInfoLog(part));
        gl.attachShader(program, part);
    }
    shader(gl.VERTEX_SHADER, `#version 300 es
        layout(location=0) in vec3 pos;
        layout(location=1) in vec4 color;
        out vec4 tint;
        void main() {
            vec2 clip = pos.xy / vec2(${width}, ${height}) * 2.0 - 1.0;
            gl_Position = vec4(clip.x, -clip.y, pos.z * 2.0 - 1.0, 1.0);
            tint = color;
        }`);
    shader(gl.FRAGMENT_SHADER, `#version 300 es
        precision highp float;
        in vec4 tint;
        out vec4 result;
        void main() { result = tint; }`);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw Error(gl.getProgramInfoLog(program));
    gl.useProgram(program);

    // scene.Vertex: three position floats followed by four color floats.
    const stride = 7 * Float32Array.BYTES_PER_ELEMENT;
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.enableVertexAttribArray(0);
    gl.enableVertexAttribArray(1);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, stride, 0);
    gl.vertexAttribPointer(1, 4, gl.FLOAT, false, stride, 12);
    gl.enable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
    gl.clearColor(17 / 255, 34 / 255, 53 / 255, 1);

    return (game, count) => {
        const data = new Uint8Array(game.memory.buffer, game.vertexData(), count * stride);
        gl.bufferData(gl.ARRAY_BUFFER, data, gl.STREAM_DRAW);
        gl.viewport(0, 0, canvas.width, canvas.height);
        gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
        gl.drawArrays(gl.TRIANGLES, 0, count);
    };
}

function play(game, draw) {
    function restart() {
        game.start(crypto.getRandomValues(new Uint32Array(1))[0]);
    }
    restart();
    title.hidden = true;
    canvas.hidden = false;
    function resize() {
        const scale = Math.min(2, canvas.clientWidth * devicePixelRatio / width);
        canvas.width = Math.round(width * scale);
        canvas.height = Math.round(height * scale);
    }
    resize();
    window.addEventListener('resize', resize);

    function move(event) {
        const box = canvas.getBoundingClientRect();
        game.move((event.clientX - box.left) * width / box.width,
                  (event.clientY - box.top) * height / box.height);
    }
    canvas.onpointerdown = event => {
        if (!event.isPrimary) return;
        canvas.setPointerCapture(event.pointerId);
        move(event);
        game.press(event.button, event.shiftKey);
    };
    canvas.onpointermove = event => { if (event.isPrimary) move(event); };
    canvas.onpointerup = event => {
        if (!event.isPrimary) return;
        move(event);
        game.release();
    };
    canvas.onlostpointercapture = game.cancel;
    window.onblur = game.cancel;
    canvas.oncontextmenu = event => event.preventDefault();
    canvas.onwheel = event => {
        event.preventDefault();
        move(event);
        const steps = event.deltaY / (event.deltaMode === 0 ? 100 : 3);
        game.zoom(Math.max(-5, Math.min(5, -steps)));
    };
    const controls = { Digit0: game.fit, Space: game.pause, Backspace: game.disconnect,
                       KeyT: event => (event.shiftKey ? game.retireTrain : game.addTrain)(), KeyF: game.toggleFreight, Tab: game.nextLine, KeyR: restart };
    window.onkeydown = event => {
        if (event.ctrlKey || event.metaKey || event.altKey || !controls[event.code]) return;
        event.preventDefault();
        if (!event.repeat) controls[event.code](event);
    };

    let last = performance.now(), score = -1;
    function frame(now) {
        draw(game, game.frame(Math.min(0.1, Math.max(0, now - last) / 1000)));
        last = now;
        if (score !== game.delivered()) {
            score = game.delivered();
            document.title = `mini fever | delivered ${score}`;
        }
        requestAnimationFrame(frame);
    }
    requestAnimationFrame(frame);
}

try {
    const gl = canvas.getContext('webgl2', { alpha: false, antialias: true });
    if (!gl) throw Error('Enable WebGL 2 in your browser and reload to play.');
    const draw = renderer(gl);
    const response = await fetch('mini-fever.wasm');
    if (!response.ok) throw Error('Could not load mini-fever.wasm. Rebuild the web target and reload.');
    const { instance } = await WebAssembly.instantiate(await response.arrayBuffer());
    start.onclick = () => play(instance.exports, draw);
    start.disabled = false;
    start.textContent = 'Start Game';
} catch (error) {
    start.hidden = true;
    status.textContent = error.message;
}
