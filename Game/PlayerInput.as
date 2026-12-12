
// First-person mouse/keyboard sampling. Keeps focus/cursor handling out of the
// game class; games can replace this controller without touching DemoGame.

class PlayerInputController
{
	float yaw = 0.0f;
	float pitch = 0.0f;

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
			return;
		}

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
			if (dx > 80.0f) dx = 80.0f;
			if (dx < -80.0f) dx = -80.0f;
			if (dy > 80.0f) dy = 80.0f;
			if (dy < -80.0f) dy = -80.0f;
		}

		yaw += dx * 0.15f;
		pitch += dy * 0.15f;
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
	}
}
