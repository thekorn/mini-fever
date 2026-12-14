const canvas = document.querySelector('canvas');
const loading = document.querySelector('main');
const byId = id => document.getElementById(id);
const start = byId('start');
const loadingStatus = loading.querySelector('[role=status]');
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
        uniform vec2 size;
        out vec4 tint;
        void main() {
            vec2 clip = pos.xy / size * 2.0 - 1.0;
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
    const size = gl.getUniformLocation(program, 'size');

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

    return (game, count, w = width, h = height) => {
        const data = new Uint8Array(game.memory.buffer, game.vertexData(), count * stride);
        gl.bufferData(gl.ARRAY_BUFFER, data, gl.STREAM_DRAW);
        gl.uniform2f(size, w, h);
        gl.viewport(0, 0, canvas.width, canvas.height);
        gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
        gl.drawArrays(gl.TRIANGLES, 0, count);
    };
}

async function startMusic(game) {
    if (!window.AudioContext) return;
    const audio = new AudioContext();
    try {
        const frames = game.musicFrames();
        const buffer = audio.createBuffer(2, frames, game.musicRate());
        const samples = new Float32Array(game.memory.buffer, game.composeMusic(), frames * 2);
        const left = buffer.getChannelData(0), right = buffer.getChannelData(1);
        for (let i = 0; i < frames; i++) {
            left[i] = samples[2 * i];
            right[i] = samples[2 * i + 1];
        }
        const source = audio.createBufferSource();
        source.buffer = buffer;
        source.loop = true;
        const volume = audio.createGain();
        volume.gain.value = game.musicGain();
        source.connect(volume).connect(audio.destination);
        source.start();

        const music = byId('music');
        music.hidden = false;
        function resume() {
            if (volume.gain.value && audio.state !== 'running') {
                audio.resume().catch(error => console.warn('Music blocked:', error));
            }
        }
        // Don't unlock a suspended context just before the first tap mutes it.
        for (const event of ['pointerup', 'keydown', 'click']) {
            window.addEventListener(event, e => { if (e.target !== music) resume(); }, true);
        }
        music.onclick = () => {
            const mute = volume.gain.value !== 0;
            volume.gain.value = mute ? 0 : game.musicGain();
            music.classList.toggle('alternate', mute);
            music.ariaLabel = mute ? 'Unmute music' : 'Mute music';
            resume();
        };
    } catch (error) {
        await audio.close();
        throw error;
    }
}

function showTitle(game, draw) {
    let sceneWidth, sceneHeight, animation, x = -1, y = -1;
    function resize() {
        const scale = Math.min(2, devicePixelRatio);
        const w = Math.max(1, canvas.clientWidth), h = Math.max(1, canvas.clientHeight);
        canvas.width = Math.round(w * scale);
        canvas.height = Math.round(h * scale);
        const layout = game.titleLayout(w, h);
        const [width, height, left, top, bw, bh] = new Float32Array(game.memory.buffer, layout, 6);
        sceneWidth = width;
        sceneHeight = height;
        Object.assign(start.style, { left: `${left}px`, top: `${top}px`, width: `${bw}px`, height: `${bh}px` });
    }
    function begin() {
        cancelAnimationFrame(animation);
        window.removeEventListener('resize', resize);
        start.remove();
        canvas.classList.remove('title');
        canvas.removeAttribute('aria-hidden');
        play(game, draw);
    }
    function frame(now) {
        draw(game, game.titleFrame(now / 1000, x, y, false, false), sceneWidth, sceneHeight);
        animation = requestAnimationFrame(frame);
    }
    function move(event) {
        if (!event.isPrimary) return;
        x = event.clientX;
        y = event.clientY;
    }
    // Deliver both edges even when a tap starts and ends between animation frames.
    start.onpointerdown = event => {
        if (!event.isPrimary || event.button !== 0) return;
        start.setPointerCapture(event.pointerId);
        move(event);
        game.titleFrame(performance.now() / 1000, x, y, true, false);
    };
    start.onpointermove = move;
    start.onpointerup = event => {
        if (!event.isPrimary || !start.hasPointerCapture(event.pointerId)) return;
        move(event);
        if (!game.titleFrame(performance.now() / 1000, x, y, false, true)) begin();
    };
    start.onpointerleave = event => { if (event.isPrimary) x = y = -1; };
    start.onlostpointercapture = window.onblur = event => {
        if (event.isPrimary === false) return;
        x = y = -1;
        game.titleFrame(performance.now() / 1000, x, y, false, true);
    };
    // Keyboard and assistive technology activate the semantic button without a pointer.
    start.onclick = event => { if (event.detail === 0) begin(); };
    loading.hidden = true;
    canvas.hidden = false;
    resize();
    frame(performance.now());
    start.hidden = false;
    window.addEventListener('resize', resize);
    startMusic(game).catch(error => console.warn('Music unavailable:', error));
}

function play(game, draw) {
    const actions = document.querySelector('footer');
    const question = byId('question');
    byId('session').hidden = byId('map').hidden = actions.hidden = false;
    byId('add').textContent = `Add train · ${game.trainPrice()}`;
    let tool = null;
    function refresh() {
        const paused = game.paused();
        byId('pause').classList.toggle('alternate', paused);
        byId('pause').ariaLabel = paused ? 'Resume' : 'Pause';
        byId('timber').ariaPressed = game.selectedLine() === 0;
        byId('tide').ariaPressed = game.selectedLine() === 1;
        byId('pan').ariaPressed = tool === 'pan';
        byId('move').ariaPressed = tool === 'move';
        const count = game.trainCount();
        byId('add').disabled = count < 0 || count === game.trainLimit();
        byId('retire').disabled = count <= 0;
        byId('move').disabled = byId('remove').disabled = count < 0;
    }
    function restart() {
        game.start(crypto.getRandomValues(new Uint32Array(1))[0], navigator.maxTouchPoints > 0);
    }
    function dismiss() {
        actions.hidden = false;
        question.hidden = true;
    }
    function run(action) {
        game.cancel();
        dismiss();
        tool = null;
        action();
        refresh();
    }
    function ask(label, action) {
        game.cancel();
        actions.hidden = true;
        question.hidden = false;
        byId('confirm').textContent = label;
        byId('confirm').onclick = () => run(action);
    }
    byId('cancel').onclick = dismiss;
    byId('restart').onclick = () => ask('Restart game?', restart);
    byId('remove').onclick = () => ask(`Remove T${game.selectedLine() + 1}?`, game.disconnect);
    byId('retire').onclick = () => ask('Retire newest train?', game.retireTrain);
    byId('add').onclick = () => run(game.addTrain);
    byId('pause').onclick = () => run(game.pause);
    byId('fit').onclick = () => run(game.fit);
    for (const [line, id] of ['timber', 'tide'].entries()) {
        byId(id).onclick = () => run(() => { if (game.selectedLine() !== line) game.nextLine(); });
    }
    for (const id of ['pan', 'move']) {
        byId(id).onclick = () => {
            const next = tool === id ? null : id;
            run(() => { tool = next; });
        };
    }
    for (const steps of [-3, 3]) {
        byId(steps > 0 ? 'in' : 'out').onclick = () => run(() => {
            game.move(width / 2, height / 2, 16);
            game.zoom(steps);
        });
    }
    run(restart);
    function resize() {
        game.cancel();
        const scale = Math.min(2, canvas.clientWidth * devicePixelRatio / width);
        canvas.width = Math.round(width * scale);
        canvas.height = Math.round(height * scale);
    }
    resize();
    window.addEventListener('resize', resize);

    function move(event) {
        const box = canvas.getBoundingClientRect();
        game.move((event.clientX - box.left) * width / box.width,
                  (event.clientY - box.top) * height / box.height,
                  event.pointerType === 'touch' ? 24 * width / box.width : 16);
    }
    canvas.onpointerdown = event => {
        if (!event.isPrimary) return;
        dismiss();
        canvas.setPointerCapture(event.pointerId);
        move(event);
        const pan = tool === 'pan' && event.button === 0;
        game.press(pan ? 1 : event.button, event.shiftKey || tool === 'move');
        if (event.button === 2) tool = null;
        refresh();
    };
    canvas.onpointermove = event => { if (event.isPrimary) move(event); };
    canvas.onpointerup = event => {
        if (!event.isPrimary) return;
        move(event);
        game.release();
        if (tool === 'move') tool = null;
        refresh();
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
                       KeyT: event => (event.shiftKey ? game.retireTrain : game.addTrain)(), Tab: game.nextLine, KeyR: restart };
    window.onkeydown = event => {
        if (event.ctrlKey || event.metaKey || event.altKey || !controls[event.code]) return;
        event.preventDefault();
        if (!event.repeat) {
            dismiss();
            tool = null;
            controls[event.code](event);
            refresh();
        }
    };

    let last = performance.now(), score = -1;
    function frame(now) {
        draw(game, game.frame(Math.max(0, now - last) / 1000));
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
    showTitle(instance.exports, draw);
} catch (error) {
    canvas.hidden = true;
    loading.hidden = false;
    start.hidden = true;
    loadingStatus.textContent = error.message;
}
