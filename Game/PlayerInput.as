
// First-person mouse/keyboard sampling. Keeps focus/cursor handling out of the
// game class; games can replace this controller without touching DemoGame.

const float MOUSE_DEGREES_PER_PIXEL = 0.15f;
const float MOUSE_ROTATION_BLEND = 0.85f;

class PlayerInputController
{
	float sensitivity = 1.0f;
	float yaw = 0.0f;
	float pitch = 0.0f;
	float target_yaw = 0.0f;
	float target_pitch = 0.0f;
	bool third_person = false;
	bool noclip = false;

	Vec2f last_mouse;
	bool mouse_centered = false;
	bool mouse_owned = false;

	void Update(InputState@ input)
	{
		CControls@ controls = getControls();
		if (controls is null) return;

		// KAGCraft's focus hack: only take the mouse while the game window is
		// active and focused, no menu is open, and the chat prompt is closed.
		bool can_capture = isWindowActive()
			&& isWindowFocused()
			&& Menu::getMainMenu() is null
			&& !IsChatPromptActive();

		CHUD@ hud = getHUD();

		if (!can_capture)
		{
			mouse_owned = false;
			mouse_centered = false;
			if (hud !is null) hud.ShowCursor();

			// Stop sending held keys/buttons while a menu or another window has
			// the focus, otherwise the player keeps walking behind the menu.
			input.Clear();
			// A view/movement mode is a persistent player choice, not a held key.
			input.Set(InputBit::noclip, noclip);
			return;
		}

		if (controls.isKeyJustPressed(KEY_KEY_V))
			third_person = !third_person;
		if (controls.isKeyJustPressed(KEY_KEY_N))
			noclip = !noclip;

		Vec2f center(getScreenWidth() * 0.5f, getScreenHeight() * 0.5f);
		Vec2f mouse = controls.getMouseScreenPos();

		bool just_owned = !mouse_owned;
		mouse_owned = true;
		if (hud !is null) hud.HideCursor();

		float dx = 0.0f;
		float dy = 0.0f;
		if (!just_owned && mouse_centered)
		{
			dx = mouse.x - last_mouse.x;
			dy = mouse.y - last_mouse.y;
		}

		float degrees = MOUSE_DEGREES_PER_PIXEL * sensitivity;
		target_yaw += dx * degrees;
		target_pitch += dy * degrees;
		if (target_pitch > 89.0f) target_pitch = 89.0f;
		if (target_pitch < -89.0f) target_pitch = -89.0f;

		// Ease the view toward the accumulated mouse target instead of
		// stepping straight to it at tick rate. The camera render pass
		// interpolates these tick samples further.
		yaw += (target_yaw - yaw) * MOUSE_ROTATION_BLEND;
		pitch += (target_pitch - pitch) * MOUSE_ROTATION_BLEND;
		if (pitch > 89.0f) pitch = 89.0f;
		if (pitch < -89.0f) pitch = -89.0f;

		// Re-center every frame. On the frame ownership is regained, skip the
		// delta so the cursor jump to the center does not snap the view.
		last_mouse = center;
		mouse_centered = true;
		controls.setMousePosition(center);

		input.Clear();
		input.yaw = yaw;
		input.pitch = pitch;
		input.Set(InputBit::forward, controls.isKeyPressed(KEY_KEY_W));
		input.Set(InputBit::back,    controls.isKeyPressed(KEY_KEY_S));
		input.Set(InputBit::left,    controls.isKeyPressed(KEY_KEY_A));
		input.Set(InputBit::right,   controls.isKeyPressed(KEY_KEY_D));
		input.Set(InputBit::jump,    controls.isKeyPressed(KEY_SPACE));
		input.Set(InputBit::sprint,  controls.isKeyPressed(KEY_LSHIFT));
		input.Set(InputBit::fire1,   controls.mousePressed1);
		input.Set(InputBit::fire2,   controls.mousePressed2);
		input.Set(InputBit::interact, controls.isKeyPressed(KEY_KEY_E));
		input.Set(InputBit::noclip, noclip);
		input.Set(InputBit::descend,
			controls.isKeyPressed(KEY_LCONTROL) || controls.isKeyPressed(KEY_RCONTROL));
	}
}
