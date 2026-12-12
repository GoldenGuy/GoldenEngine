
// Static demo level: the five boxes, the spinner and the ground. Physics boxes
// are added on both sides so client prediction uses the same collision world.

void AddDemoPhysics()
{
	for (int i = 0; i < 5; i++)
	{
		Vec3f pos(-6.0f + i * 3.0f, 1.0f, 16.0f);
		GetPhysics().AddBox(AABB(pos - Vec3f(1.0f, 1.0f, 1.0f),
			pos + Vec3f(1.0f, 1.0f, 1.0f)));
	}

	Vec3f spinner_pos(0.0f, 2.0f, 14.0f);
	GetPhysics().AddBox(AABB(spinner_pos - Vec3f(0.5f, 0.5f, 0.5f),
		spinner_pos + Vec3f(0.5f, 0.5f, 0.5f)));
}

void SpawnDemoWorld(Game@ game)
{
	SkyboxEntity@ skybox = SkyboxEntity();
	skybox.type = 4;
	skybox.SetName("skybox");
	game.entities.Add(skybox);

	for (int i = 0; i < 5; i++)
	{
		PropEntity@ prop = PropEntity();
		prop.type = 1;
		Vec3f pos(-6.0f + i * 3.0f, 1.0f, 16.0f);
		prop.SetPosition(pos);
		prop.SetName("prop" + i);
		game.entities.Add(prop);
	}

	SpinnerEntity@ spinner = SpinnerEntity();
	spinner.type = 2;
	Vec3f spinner_pos(0.0f, 2.0f, 14.0f);
	spinner.SetPosition(spinner_pos);
	spinner.SetName("spinner");
	game.entities.Add(spinner);

	GroundEntity@ ground = GroundEntity();
	ground.type = 5;
	ground.SetPosition(Vec3f(0.0f, -0.5f, 0.0f));
	ground.SetName("ground");
	game.entities.Add(ground);
}
