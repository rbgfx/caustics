# frozen_string_literal: true

require "caustics"

SCENE = Caustics::Scene.build do
  camera from: [0, 1, 5], to: [0, 0.2, 0], fov: 40
  sphere center: [0, -100.5, 0], radius: 100, material: lambertian([0.5, 0.55, 0.6])
  sphere center: [-1.1, 0, 0], radius: 0.5, material: lambertian([0.8, 0.3, 0.2])
  sphere center: [0, 0, 0], radius: 0.5, material: dielectric(1.5)
  sphere center: [1.1, 0, 0], radius: 0.5, material: metal([0.9, 0.7, 0.4], fuzz: 0.05)
  sphere center: [2, 3, 1], radius: 1, material: diffuse_light([4, 3.5, 3])
end
